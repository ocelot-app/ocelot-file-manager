import Foundation

/// Every other format through `/usr/bin/tar` (libarchive, shipped with every
/// macOS): bzip2 tars, 7z, rar, cpio, xar, iso. The parser runs in its own
/// process, so a hostile file can crash the tool but not Ocelot. Listing uses
/// the mtree format (stable, machine-readable); one entry streams to stdout,
/// several extract in one pass (solid archives decompress from the start on
/// every run); names go byte-exactly as listed, glob characters escaped.
/// Every run is confined (`ArchiveToolSandbox`): it writes files only in the
/// folder of a batch (a staging folder, or Extract All's new folder), and
/// nowhere when listing or streaming.
struct ProcessArchiveReader: ArchiveReader {
  static let tool = "/usr/bin/tar"
  static let listingTimeout: TimeInterval = 60
  static let extractionTimeout: TimeInterval = 10 * 60
  /// bsdtar's prompt for an encrypted entry. With no terminal and stdin on
  /// /dev/null it cannot read one and asks again in a loop for about 8 s,
  /// so the first prompt ends the run ("--passphrase" cannot help: in the
  /// listing's create mode it applies to the archive being written).
  static let passphrasePrompt = "Enter passphrase"

  /// How long the exact listing may take before the quick one replaces it: a
  /// small archive is read whole in this time.
  static let exactListingBudget: TimeInterval = 1.5

  let fileURL: URL
  /// Nil: only the exact listing will do, however long it takes. An archive
  /// that is saved into is compared with its listing, dates included, so two
  /// looks at it must never list it in two ways.
  var exactListingBudget: TimeInterval?
  /// A batch the tool writes itself is watched through the disk's free space.
  var reserve = StartupDiskReserve.system

  /// For a file of `format`: a compressed tar has to be unpacked for any
  /// listing, and it can be saved into; the others can be listed quickly.
  init(fileURL: URL, format: ArchiveFormat) throws {
    try self.init(fileURL: fileURL)
    if format != .tarBzip2 { exactListingBudget = Self.exactListingBudget }
  }

  init(fileURL: URL) throws {
    self.fileURL = fileURL
    guard FileManager.default.isExecutableFile(atPath: Self.tool) else {
      throw ArchiveReadError.toolFailed(status: -1, message: "\(Self.tool) is missing")
    }
  }

  // MARK: Listing

  func readEntries() throws -> [ArchiveEntry] {
    if let exact = try readExactEntries(within: exactListingBudget ?? Self.listingTimeout) {
      return exact
    }
    guard exactListingBudget != nil else { throw ArchiveReadError.timedOut }
    return try readTable()
  }

  /// Nil when the archive is too big to be read whole in `budget`.
  private func readExactEntries(within budget: TimeInterval) throws -> [ArchiveEntry]? {
    // Converting to mtree reads every entry's data, so an encrypted archive
    // fails right here and is reported as such.
    let command = try ArchiveToolSandbox.command(
      Self.tool,
      arguments: [
        "-cf", "-", "--format=mtree", "--options=!all,type,size,time",
        "@" + fileURL.path,
      ])
    let result = try ToolRunner.run(
      command.executable, arguments: command.arguments,
      timeout: budget, stopWhenStderrContains: Self.passphrasePrompt)
    if result.timedOut { return nil }
    if result.status != 0 { throw Self.classify(result) }
    let entries = Self.parseMtree(result.stdout)
    guard result.stderr.contains(Self.strippedRootNotice) else { return entries }
    return Self.namingRoots(entries, names: try readNames())
  }

  /// bsdtar says this when it prints `/a/b` as `./a/b`. An extraction finds
  /// such an entry only by the name the archive has.
  private static let strippedRootNotice = "Removing leading '/'"

  /// `entries` with the full paths among `names` as the names to extract by.
  private static func namingRoots(_ entries: [ArchiveEntry], names: [String]) -> [ArchiveEntry] {
    var fullPaths: [String: String] = [:]
    for name in names where name.hasPrefix("/") {
      if let path = ArchiveIndex.normalize(name) { fullPaths[path] = name }
    }
    return entries.map { entry in
      guard let path = ArchiveIndex.normalize(entry.path), let full = fullPaths[path] else {
        return entry
      }
      return entry.with(locator: .tool(rawName: full))
    }
  }

  /// `./a\040b time=1.5 type=file size=5`; links, pipes and devices are listed as `special`.
  static func parseMtree(_ data: Data) -> [ArchiveEntry] {
    var entries: [ArchiveEntry] = []
    for line in data.split(separator: UInt8(ascii: "\n")) {
      guard let first = line.first, first != UInt8(ascii: "#") else { continue }
      let fields = line.split(separator: UInt8(ascii: " "), omittingEmptySubsequences: true)
      guard let rawName = fields.first.map({ String(decoding: $0, as: UTF8.self) }) else {
        continue
      }
      var type = ""
      var size: Int64 = 0
      var time: Double?
      for field in fields.dropFirst() {
        let text = String(decoding: field, as: UTF8.self)
        if text.hasPrefix("type=") {
          type = String(text.dropFirst(5))
        } else if text.hasPrefix("size=") {
          // The tool's claim: a negative or absurd size is not an entry to show.
          guard let declared = Int64(text.dropFirst(5)), TarReader.isPlausibleSize(declared) else {
            type = ""
            break
          }
          size = declared
        } else if text.hasPrefix("time=") {
          time = Double(text.dropFirst(5)).flatMap { $0.isFinite ? $0 : nil }
        }
      }
      guard !type.isEmpty else { continue }
      let name = unescapeMtree(rawName)
      if name == "." || name == "./" { continue }
      entries.append(
        entry(
          name, kind: kind(ofMtreeType: type), size: size,
          modified: time.map { Date(timeIntervalSince1970: $0) }))
    }
    return entries
  }

  enum Kind {
    case file
    case folder
    case special(ArchiveEntry.Special)
  }

  private static func kind(ofMtreeType type: String) -> Kind {
    switch type {
    case "file": return .file
    case "dir": return .folder
    case "link": return .special(.link)
    default: return .special(.device)
    }
  }

  static func entry(_ name: String, kind: Kind, size: Int64, modified: Date?) -> ArchiveEntry {
    let locator = ArchiveEntry.Locator.tool(rawName: name)
    switch kind {
    case .file:
      return ArchiveEntry(
        path: name, isDirectory: false, size: size, modified: modified, locator: locator)
    case .folder:
      return ArchiveEntry(
        path: name, isDirectory: true, size: 0, modified: modified, locator: locator)
    case .special(let special):
      var entry = ArchiveEntry(
        path: name, isDirectory: false, size: 0, modified: modified, isExtractable: false,
        locator: locator)
      entry.special = special
      return entry
    }
  }

  /// mtree escapes bytes outside printable ASCII as `\ooo` (octal); `\\` is a backslash.
  static func unescapeMtree(_ text: String) -> String {
    var bytes: [UInt8] = []
    let input = Array(text.utf8)
    var index = 0
    while index < input.count {
      let byte = input[index]
      if byte == UInt8(ascii: "\\"), index + 3 < input.count,
        let value = UInt8(
          String(decoding: input[(index + 1)...(index + 3)], as: UTF8.self), radix: 8)
      {
        bytes.append(value)
        index += 4
      } else if byte == UInt8(ascii: "\\"), index + 1 < input.count,
        input[index + 1] == UInt8(ascii: "\\")
      {
        bytes.append(byte)
        index += 2
      } else {
        bytes.append(byte)
        index += 1
      }
    }
    return String(decoding: bytes, as: UTF8.self)
  }

  // MARK: Extraction

  func extract(
    _ entry: ArchiveEntry, to destination: URL, password: String?, progress: (Int64) -> Void
  ) throws {
    guard case .tool(let rawName) = entry.locator else {
      throw ArchiveReadError.corrupt("not a tool entry")
    }
    guard entry.isExtractable, !entry.isDirectory else {
      throw ArchiveReadError.unsupportedEntry("not a regular file")
    }
    var sink = try ExtractionSink(destination: destination, declaredSize: entry.size)
    do {
      var writeError: Error?
      let command = try ArchiveToolSandbox.command(
        Self.tool, arguments: ["-xOf", fileURL.path, Self.escapingGlob(rawName)])
      let result = try ToolRunner.run(
        command.executable, arguments: command.arguments,
        timeout: Self.extractionTimeout, stopWhenStderrContains: Self.passphrasePrompt
      ) { chunk in
        do {
          try sink.write(chunk)
          progress(Int64(chunk.count))
          return true
        } catch {
          writeError = error
          return false
        }
      }
      if let writeError { throw writeError }
      if result.timedOut { throw ArchiveReadError.timedOut }
      if result.status != 0 { throw Self.classify(result) }
      try sink.closeCheckingSize()
    } catch {
      // The tool writes the data first and reports a bad block after it: a file
      // of the declared size would pass for a good extraction next time.
      try? FileManager.default.removeItem(at: destination)
      throw error
    }
  }

  // MARK: Batch extraction

  /// Names per `tar` run: well inside the argument-size limit, however long the paths.
  static let namesPerBatch = 256

  /// Solid archives (most 7z and rar) decompress from their start for every
  /// `tar -xOf name`, so one run per entry made 400 small files take minutes
  /// instead of half a second. A batch is extracted in one pass into a
  /// staging folder beside the first file (so on its disk, inside the
  /// folder being extracted to), then each file is checked and moved into place.
  func extract(
    _ entries: [ArchiveEntry], password: String?, destination: (ArchiveEntry) -> URL,
    progress: (Int64) -> Void
  ) throws {
    let batches = try Self.batches(of: entries)
    guard let first = batches.first?.first else { return }
    let staging = try Self.makeStaging(beside: destination(first))
    defer { try? FileManager.default.removeItem(at: staging) }
    for batch in batches {
      try Task.checkCancellation()
      try extractBatch(batch, into: staging)
      for entry in batch {
        try Self.place(entry, from: staging, to: destination(entry))
        progress(entry.size)
      }
    }
  }

  /// Extract All writes straight into its new, empty folder: the tool can
  /// overwrite nothing of the user's there, and a run cut short (even by a
  /// crash) leaves no hidden folder beside the half-extracted items.
  func extractAll(
    _ entries: [ArchiveEntry], into folder: URL, password: String?,
    progress: (Int64) -> Void
  ) throws {
    for batch in try Self.batches(of: entries) {
      try Task.checkCancellation()
      try extractBatch(batch, into: folder)
      for entry in batch {
        _ = try Self.checkedFile(entry, in: folder)
        progress(entry.size)
      }
    }
  }

  /// The files of `entries` in runs of `namesPerBatch`; anything but a
  /// regular file refuses the whole extraction before the tool starts.
  private static func batches(of entries: [ArchiveEntry]) throws -> [[ArchiveEntry]] {
    let files = entries.filter { !$0.isDirectory }
    if files.contains(where: { !$0.isExtractable }) {
      throw ArchiveReadError.unsupportedEntry("not a regular file")
    }
    return stride(from: 0, to: files.count, by: namesPerBatch).map { start in
      Array(files[start..<min(start + namesPerBatch, files.count)])
    }
  }

  /// A hidden folder of its own: the tool may overwrite only what it wrote,
  /// and a run cut short leaves nothing outside the folder being extracted to.
  private static func makeStaging(beside target: URL) throws -> URL {
    let staging = target.deletingLastPathComponent().appendingPathComponent(
      ".\(AppIdentity.systemName)-extracting-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
    return staging
  }

  /// The tool writes on its own, so the free space tells how much it
  /// wrote: past the batch's listed size it stops at the startup disk's reserve.
  private func extractBatch(_ batch: [ArchiveEntry], into folder: URL) throws {
    let names = try batch.map { try Self.escapingGlob(Self.rawName(of: $0)) }
    let command = try ArchiveToolSandbox.command(
      Self.tool, arguments: ["-x", "-f", fileURL.path, "-C", folder.path] + names,
      writable: folder)
    let declared = ArchiveEntry.totalFileSize(of: batch)
    let freeBefore = reserve.free(folder)
    var outgrew = false
    let result = try ToolRunner.run(
      command.executable, arguments: command.arguments,
      timeout: Self.extractionTimeout, stopWhenStderrContains: Self.passphrasePrompt,
      shouldStop: {
        outgrew = reserve.stopsTool(declared: declared, freeBefore: freeBefore, at: folder)
        return outgrew
      })
    if outgrew { throw ArchiveReadError.wouldFillStartupDisk }
    if result.timedOut { throw ArchiveReadError.timedOut }
    if result.status != 0 { throw Self.classify(result) }
  }

  private static func rawName(of entry: ArchiveEntry) throws -> String {
    guard case .tool(let rawName) = entry.locator else {
      throw ArchiveReadError.corrupt("not a tool entry")
    }
    return rawName
  }

  /// What `tar` left is checked like a streamed entry: a regular file (never
  /// a link; bsdtar also refuses `..`, absolute paths and writing through
  /// links on its own), inside the folder it wrote to, of the declared size.
  private static func checkedFile(_ entry: ArchiveEntry, in folder: URL) throws -> URL {
    let extracted = folder.appendingPathComponent(try rawName(of: entry)).standardizedFileURL
    guard FSIdentity.path(extracted.path, isInside: folder.standardizedFileURL.path) else {
      throw ArchiveReadError.corrupt("entry \(entry.path) leaves its folder")
    }
    let values = try? extracted.resourceValues(forKeys: [
      .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
    ])
    guard values?.isRegularFile == true, values?.isSymbolicLink != true else {
      throw ArchiveReadError.unsupportedEntry("not a regular file")
    }
    let written = Int64(values?.fileSize ?? -1)
    guard written == entry.size else {
      throw ArchiveReadError.integrity("expected \(entry.size) bytes, got \(written)")
    }
    return extracted
  }

  private static func place(_ entry: ArchiveEntry, from staging: URL, to target: URL) throws {
    let extracted = try checkedFile(entry, in: staging)
    let fm = FileManager.default
    try fm.createDirectory(
      at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
    try fm.moveItem(at: extracted, to: target)
  }

  /// bsdtar treats member names as globs: `*`, `?`, `[` and `\` are escaped.
  static func escapingGlob(_ name: String) -> String {
    var out = ""
    for character in name {
      if "*?[\\".contains(character) { out.append("\\") }
      out.append(character)
    }
    return out
  }

  static func classify(_ result: ToolRunner.Result) -> ArchiveReadError {
    let message = result.stderr.lowercased()
    if message.contains("passphrase") || message.contains("encrypt") {
      return .encryptedUnsupported
    }
    if message.contains("truncated") { return .truncated }
    if message.contains("unrecognized archive format") || message.contains("damaged") {
      return .corrupt(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    return .toolFailed(
      status: result.status, message: result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
  }
}
