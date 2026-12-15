import Foundation

/// Every other format through `/usr/bin/tar` (libarchive, shipped with every
/// macOS): bzip2 tars, 7z, rar, cpio, xar, iso. The parser runs in its own
/// process, so a hostile file can crash the tool but not Ocelot. Listing uses
/// the mtree format (stable, machine-readable); one entry streams to stdout,
/// several extract in one pass (solid archives decompress from the start on
/// every run); names go byte-exactly as listed, glob characters escaped.
struct ProcessArchiveReader: ArchiveReader {
  static let tool = "/usr/bin/tar"
  static let listingTimeout: TimeInterval = 60
  static let extractionTimeout: TimeInterval = 10 * 60
  /// bsdtar's prompt for an encrypted entry. With no terminal and stdin on
  /// /dev/null it cannot read one and asks again in a loop for about 8 s,
  /// so the first prompt ends the run ("--passphrase" cannot help: in the
  /// listing's create mode it applies to the archive being written).
  static let passphrasePrompt = "Enter passphrase"

  private let fileURL: URL

  init(fileURL: URL) throws {
    self.fileURL = fileURL
    guard FileManager.default.isExecutableFile(atPath: Self.tool) else {
      throw ArchiveReadError.toolFailed(status: -1, message: "\(Self.tool) is missing")
    }
  }

  // MARK: Listing

  func readEntries() throws -> [ArchiveEntry] {
    // Converting to mtree reads every entry's data, so an encrypted archive
    // fails right here and is reported as such.
    let result = try ToolRunner.run(
      Self.tool,
      arguments: [
        "-cf", "-", "--format=mtree", "--options=!all,type,size,time",
        "@" + fileURL.path,
      ],
      timeout: Self.listingTimeout, stopWhenStderrContains: Self.passphrasePrompt)
    if result.timedOut { throw ArchiveReadError.timedOut }
    if result.status != 0 { throw Self.classify(result) }
    return Self.parseMtree(result.stdout)
  }

  /// `./a\040b time=1.5 type=file size=5`; types other than file/dir (links, devices) are skipped.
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
      guard type == "file" || type == "dir" else { continue }
      let name = unescapeMtree(rawName)
      if name == "." || name == "./" { continue }
      entries.append(
        ArchiveEntry(
          path: name, isDirectory: type == "dir", size: type == "dir" ? 0 : size,
          modified: time.map { Date(timeIntervalSince1970: $0) },
          locator: .tool(rawName: name)))
    }
    return entries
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
      let result = try ToolRunner.run(
        Self.tool, arguments: ["-xOf", fileURL.path, Self.escapingGlob(rawName)],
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
  /// staging folder on the destination's volume, then each file moves into place.
  func extract(
    _ entries: [ArchiveEntry], password: String?, destination: (ArchiveEntry) -> URL,
    progress: (Int64) -> Void
  ) throws {
    let files = entries.filter { !$0.isDirectory }
    guard let first = files.first else { return }
    if files.contains(where: { !$0.isExtractable }) {
      throw ArchiveReadError.unsupportedEntry("not a regular file")
    }
    let fm = FileManager.default
    let firstTarget = destination(first)
    try fm.createDirectory(
      at: firstTarget.deletingLastPathComponent(), withIntermediateDirectories: true)
    let staging = try fm.url(
      for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: firstTarget,
      create: true)
    defer { try? fm.removeItem(at: staging) }
    for start in stride(from: 0, to: files.count, by: Self.namesPerBatch) {
      try Task.checkCancellation()
      let batch = Array(files[start..<min(start + Self.namesPerBatch, files.count)])
      try extractBatch(batch, into: staging)
      for entry in batch {
        try Self.place(entry, from: staging, to: destination(entry))
        progress(entry.size)
      }
    }
  }

  private func extractBatch(_ batch: [ArchiveEntry], into staging: URL) throws {
    let names = try batch.map { try Self.escapingGlob(Self.rawName(of: $0)) }
    let result = try ToolRunner.run(
      Self.tool, arguments: ["-x", "-f", fileURL.path, "-C", staging.path] + names,
      timeout: Self.extractionTimeout, stopWhenStderrContains: Self.passphrasePrompt)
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
  /// links on its own), inside the staging folder, of the declared size.
  private static func place(_ entry: ArchiveEntry, from staging: URL, to target: URL) throws {
    let extracted = staging.appendingPathComponent(try rawName(of: entry)).standardizedFileURL
    guard FSIdentity.path(extracted.path, isInside: staging.standardizedFileURL.path) else {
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

  private static func classify(_ result: ToolRunner.Result) -> ArchiveReadError {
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
