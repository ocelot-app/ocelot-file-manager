import Foundation

public enum ArchiveError: Error, Equatable, Sendable {
  case toolFailed(status: Int32, message: String)
  case nothingToCompress
  /// The selection holds a pipe, a socket or a device: the archiver waits on
  /// the first for ever and fails on the others.
  case specialFile(name: String)
}

extension ArchiveError: LocalizedError {
  public var errorDescription: String? {
    switch self {
    case .specialFile(let name):
      return String(
        localized:
          "“\(NameDirection.isolated(name))” is a pipe, a socket or a device and can’t be compressed."
      )
    case .toolFailed(_, let message):
      // The archiver's own words, when it said any.
      return message.isEmpty ? nil : message
    case .nothingToCompress:
      return nil
    }
  }
}

/// Zip creation through Apple's `ditto` (the system's archiver: resource
/// forks and metadata preserved). Foundation `Process` only — no
/// third-party code. Browsing archives as folders and extracting them is
/// ArchiveProvider's job.
public struct ArchiveService: Sendable {
  public init() {}

  /// Compresses `sources` (all in the same folder) into `dir/<name>.zip`;
  /// name = the single item's name or "Archive"; collisions get keep-both names.
  /// Returns the created archive URL. Runs the tool off the calling executor;
  /// cancelling the calling task terminates the tool.
  ///
  /// The archive is written under a hidden name and renamed into place only
  /// onto a free name: a name taken meanwhile (another Compress, a link) is
  /// never written through or over, and a cut-short archive never shows.
  public func zip(_ sources: [URL], into dir: URL) async throws -> URL {
    guard !sources.isEmpty else { throw ArchiveError.nothingToCompress }
    let baseName =
      sources.count == 1
      ? sources[0].deletingPathExtension().lastPathComponent
      : String(localized: "Archive")
    let wanted = dir.appendingPathComponent(baseName + ".zip")
    // The doc's promise needs the caller's cancellation passed on: a detached
    // task is not cancelled with the task that awaits it.
    let work = Task.detached(priority: .userInitiated) {
      let output = dir.appendingPathComponent(StagingLedger.stagingName())
      let note = StagingLedger.note(output)
      defer {
        try? FileManager.default.removeItem(at: output)  // still there only after a failure
        note.close()
      }
      if let special = try SpecialFile.first(in: sources) {
        throw ArchiveError.specialFile(name: special.lastPathComponent)
      }
      let wide = ZipWideRecords()
      let survey = try wide.survey(sources)
      try await Self.archive(sources, in: dir, to: output)
      try wide.add(to: output, survey: survey)
      return try Self.renameIntoPlace(output, wanted: wanted, in: dir)
    }
    return try await withTaskCancellationHandler {
      try await work.value
    } onCancel: {
      work.cancel()
    }
  }

  private static func archive(_ sources: [URL], in dir: URL, to output: URL) async throws {
    if sources.count == 1 {
      try await runDitto(
        ["-c", "-k", "--sequesterRsrc", "--keepParent", sources[0].path, output.path])
      return
    }
    // ditto refuses multiple sources: stage them in a hidden sibling folder
    // (APFS clones: instant, no extra space; elsewhere a copy that Cancel
    // stops), archive the folder, drop it.
    let staging = dir.appendingPathComponent(StagingLedger.stagingName(), isDirectory: true)
    let note = StagingLedger.note(staging)
    defer {
      try? FileManager.default.removeItem(at: staging)
      note.close()
    }
    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
    let copier = FileCopier()
    for source in sources {
      try Task.checkCancellation()
      // The tree copy takes any item, not only a package: clones, links as links, stops on Cancel.
      try copier.copyPackage(
        source, to: staging.appendingPathComponent(source.lastPathComponent)
      ) { _, _ in }
    }
    try await runDitto(["-c", "-k", "--sequesterRsrc", staging.path, output.path])
  }

  /// Tries the keep-both names in turn until one is free at the moment of
  /// the rename (RENAME_EXCL): a name that is taken, even by a link that
  /// leads nowhere, is passed over, never replaced.
  private static func renameIntoPlace(_ output: URL, wanted: URL, in dir: URL) throws -> URL {
    var skipped = Set<String>()
    for _ in 0..<maxNameAttempts {
      let target = KeepBothNamer.uniqueURL(for: wanted, in: dir, isDirectory: false) { candidate in
        skipped.contains(candidate.lastPathComponent) || FSIdentity.exists(candidate)
      }
      let code = FileCopier.placeExclusively(output, at: target)
      if code == 0 { return target }
      guard code == EEXIST else {
        throw FileCopier.error(for: code, source: output, target: target)
      }
      skipped.insert(target.lastPathComponent)
    }
    throw FileCopier.error(for: EEXIST, source: output, target: wanted)
  }

  /// Each attempt lost a race for a name to another writer; this many in a
  /// row means something keeps creating them, and the user should hear so.
  private static let maxNameAttempts = 100

  /// A cancelled or failed run may leave a cut-short archive; the caller removes it.
  private static func runDitto(_ arguments: [String]) async throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    process.arguments = arguments
    let stderr = Pipe()
    process.standardError = stderr
    process.standardOutput = FileHandle.nullDevice
    // Two things end a run: the process exits, and its stderr reaches EOF
    // (drained, or a child blocked on a full pipe never exits). Neither blocks
    // a thread of the cooperative pool; `waitUntilExit` is not used — on a GCD
    // thread it waits on a run loop that may never be woken.
    let finished = DispatchGroup()
    finished.enter()
    finished.enter()
    process.terminationHandler = { _ in finished.leave() }
    let collected = CollectedText()
    try process.run()
    DispatchQueue.global(qos: .userInitiated).async {
      collected.set(stderr.fileHandleForReading.readDataToEndOfFile())
      finished.leave()
    }
    let message: String = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        finished.notify(queue: .global(qos: .userInitiated)) {
          continuation.resume(returning: collected.text)
        }
      }
    } onCancel: {
      process.terminate()
    }
    try Task.checkCancellation()
    if process.terminationStatus != 0 {
      throw ArchiveError.toolFailed(status: process.terminationStatus, message: message)
    }
  }
}

/// A tool's stderr, handed from the reading thread to the waiting task.
private final class CollectedText: @unchecked Sendable {
  private let lock = NSLock()
  // Guarded by `lock`.
  private var data = Data()
  func set(_ data: Data) {
    lock.lock()
    self.data = data
    lock.unlock()
  }
  var text: String {
    lock.lock()
    defer { lock.unlock() }
    return String(data: data, encoding: .utf8) ?? ""
  }
}
