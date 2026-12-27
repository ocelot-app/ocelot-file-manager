import Foundation

/// 7z and cpio archives are written again in full by the system's `tar`
/// (libarchive): it reads every entry of the old archive but the one to
/// replace, and adds the changed file under that entry's name, mode and
/// owner. Nothing here is copied as bytes, so the result is trusted only
/// after two listings with a SHA-256 of every entry agree (`check`).
///
/// That check sees an archive only as the tool reads it, so a format the
/// tool reads wrongly is not written at all: in a xar it cuts a long name
/// with letters outside ASCII short, and the new archive would hold the
/// short name while both listings agree.
struct ToolArchiveUpdater {
  enum Kind: Equatable {
    case sevenZip, cpioPortable, cpioNew

    /// The name `tar --format` takes.
    var formatName: String {
      switch self {
      case .sevenZip: return "7zip"
      case .cpioPortable: return "odc"
      case .cpioNew: return "newc"
      }
    }
  }

  // MARK: Which format

  private static let isoMarkAt: UInt64 = 0x8001
  private static let isoMark = Data("CD001".utf8)

  /// The format by the file's first bytes. Throws for the formats no safe
  /// writer exists for: rar (only its maker's tool writes it), iso (a disc
  /// image written again loses its boot record and volume data), xar (see
  /// above), binary and checksummed cpio.
  static func kind(of archive: URL) throws -> Kind {
    let handle = try FileHandle(forReadingFrom: archive)
    defer { try? handle.close() }
    let head = [UInt8](try handle.read(upToCount: 8) ?? Data())
    func starts(_ magic: [UInt8]) -> Bool { head.starts(with: magic) }
    if starts([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]) { return .sevenZip }
    if starts(Array("070707".utf8)) { return .cpioPortable }
    if starts(Array("070701".utf8)) { return .cpioNew }
    if starts(Array("070702".utf8)) { throw ArchiveUpdateError.unsupported("cpio with checksums") }
    if starts([0xC7, 0x71]) || starts([0x71, 0xC7]) {
      throw ArchiveUpdateError.unsupported("binary cpio")
    }
    if starts(Array("xar!".utf8)) { throw ArchiveUpdateError.formatNotWritable("XAR") }
    if starts([0x52, 0x61, 0x72, 0x21]) { throw ArchiveUpdateError.formatNotWritable("RAR") }
    try handle.seek(toOffset: isoMarkAt)
    if try handle.read(upToCount: isoMark.count) == isoMark {
      throw ArchiveUpdateError.formatNotWritable("ISO")
    }
    throw ArchiveUpdateError.formatNotWritable(
      ArchiveFormat.displayName(forName: archive.lastPathComponent))
  }

  // MARK: Listings

  /// What `tar` says of each entry, by the entry's name as the archive has
  /// it: kind, size, date, mode, owner, link count and SHA-256. A name
  /// listed twice has two lines.
  typealias Listing = [String: [String]]

  static let listedFacts =
    "--options=!all,type,size,time,mode,link,nlink,uid,gid,uname,gname,sha256digest"

  /// Reads every entry's data (for the digests): as long as an extraction.
  static func listing(of archive: URL) throws -> Listing {
    let command = try ArchiveToolSandbox.command(
      ArchiveUpdateTools.tar,
      arguments: ["-cf", "-", "--format=mtree", listedFacts, "@" + archive.path])
    let result = try ToolRunner.run(
      command.executable, arguments: command.arguments, timeout: ArchiveUpdateTools.timeout,
      stopWhenStderrContains: ProcessArchiveReader.passphrasePrompt,
      shouldStop: { Task.isCancelled })
    if result.stderr.contains(ProcessArchiveReader.passphrasePrompt) {
      throw ArchiveUpdateError.encrypted
    }
    try ArchiveUpdateTools.check(result)
    var listing: Listing = [:]
    for line in result.stdout.split(separator: UInt8(ascii: "\n")) {
      guard let first = line.first, first != UInt8(ascii: "#") else { continue }
      let text = String(decoding: line, as: UTF8.self)
      guard let space = text.firstIndex(of: " ") else { continue }
      let name = ProcessArchiveReader.unescapeMtree(String(text[..<space]))
      listing[name, default: []].append(String(text[text.index(after: space)...]))
    }
    return listing
  }

  /// `key=value` words of one listing line.
  static func facts(_ line: String) -> [String: String] {
    var facts: [String: String] = [:]
    for word in line.split(separator: " ") {
      guard let equals = word.firstIndex(of: "=") else { continue }
      facts[String(word[..<equals])] = String(word[word.index(after: equals)...])
    }
    return facts
  }

  // MARK: Writing

  /// Builds `new` (in `folder`, which the tool may write to) from `old`
  /// with the entry named `rawName` replaced by `file`. Returns the old
  /// archive's listing for `check`.
  static func rewrite(
    _ old: URL, kind: Kind, replacing rawName: String, with file: URL, modified: Date,
    to new: URL, in folder: URL
  ) throws -> Listing {
    let before = try listing(of: old)
    guard let lines = before[rawName] else { throw ArchiveUpdateError.entryChanged }
    guard lines.count == 1, let line = lines.first else { throw ArchiveUpdateError.duplicateName }
    let was = facts(line)
    guard was["type"] == "file" else {
      throw ArchiveUpdateError.unsupported("not a plain file entry")
    }
    // The other names of a hard-linked file would point at nothing, or at the old bytes.
    if let links = was["nlink"].flatMap({ Int($0) }), links > 1 {
      throw ArchiveUpdateError.hardLink
    }
    // The exclusion below would take a new file of the entry's name too: it
    // goes in under a name of its own, which the substitution changes.
    let temporaryName = "ocelot-new-\(UUID().uuidString)"
    let spec = folder.appendingPathComponent("spec.mtree")
    defer { try? FileManager.default.removeItem(at: spec) }
    try Data(specLine(name: temporaryName, was: was, file: file, modified: modified).utf8)
      .write(to: spec)
    let command = try ArchiveToolSandbox.command(
      ArchiveUpdateTools.tar,
      arguments: [
        "-c", "-f", new.path, "--format=\(kind.formatName)",
        "--exclude", "^" + ProcessArchiveReader.escapingGlob(rawName),
        "-s", try substitution(from: temporaryName, to: rawName),
        "@" + old.path, "@" + spec.path,
      ], writable: folder)
    // The writer of 7z keeps the packed data in a temporary file
    // first: it goes where the tool may write, and is gone with the folder.
    try ArchiveUpdateTools.check(
      ToolRunner.run(
        command.executable, arguments: command.arguments, timeout: ArchiveUpdateTools.timeout,
        environment: ["TMPDIR": folder.path], shouldStop: { Task.isCancelled }))
    return before
  }

  /// One mtree entry: the changed file's bytes under the old entry's mode and owner.
  static func specLine(name: String, was: [String: String], file: URL, modified: Date) -> String {
    var words = [name, "type=file"]
    // Already in mtree's own escaped form, as the listing printed them.
    for key in ["mode", "uid", "gid", "uname", "gname"] {
      if let value = was[key] { words.append("\(key)=\(value)") }
    }
    words.append("time=\(listedTime(modified))")
    words.append("contents=\(escapedForMtree(file.path))")
    return "#mtree\n" + words.joined(separator: " ") + "\n"
  }

  /// A date as the tool's list holds it: seconds, a period, then the
  /// nanoseconds as a whole number. All nine digits are written, since
  /// "5.5" is read as five nanoseconds past the second, not half a second.
  static func listedTime(_ date: Date) -> String {
    let total = date.timeIntervalSince1970
    let seconds = total.rounded(.down)
    let nanoseconds = Int(((total - seconds) * 1_000_000_000).rounded(.down))
    let digits = String(min(max(nanoseconds, 0), 999_999_999))
    return "\(Int64(seconds))." + String(repeating: "0", count: 9 - digits.count) + digits
  }

  /// Every byte outside a plain set as `\ooo`, which mtree reads back.
  static func escapedForMtree(_ text: String) -> String {
    var out = ""
    for byte in text.utf8 {
      let scalar = Unicode.Scalar(byte)
      let isPlain =
        byte < 0x80
        && (CharacterSet.alphanumerics.contains(scalar) || "._/-".unicodeScalars.contains(scalar))
      if isPlain {
        out.unicodeScalars.append(scalar)
      } else {
        let digits = String(byte, radix: 8)
        out += "\\" + String(repeating: "0", count: 3 - digits.count) + digits
      }
    }
    return out
  }

  /// `tar -s` takes `<d>pattern<d>replacement<d>` with any delimiter and no
  /// way to escape it, so one the name does not contain is chosen. In the
  /// replacement `~` and `\` have a meaning and are escaped.
  static func substitution(from temporaryName: String, to name: String) throws -> String {
    let candidates: [Character] = ["|", "#", ",", ";", "@", "%", "!", "\u{1}"]
    guard let delimiter = candidates.first(where: { !name.contains($0) }) else {
      throw ArchiveUpdateError.unsupported("entry name")
    }
    var replacement = ""
    for character in name {
      if character == "~" || character == "\\" { replacement.append("\\") }
      replacement.append(character)
    }
    return "\(delimiter)^\(temporaryName)$\(delimiter)\(replacement)\(delimiter)"
  }

  // MARK: Check

  /// The new archive lists every other entry exactly as the old one did
  /// (SHA-256 included), and the replaced entry with the changed file's
  /// size and SHA-256 under its old mode.
  /// Returns the replaced entry as the reader will list it.
  static func check(
    _ new: URL, against before: Listing, replacing rawName: String, file: URL
  ) throws {
    let after = try listing(of: new)
    guard Set(after.keys) == Set(before.keys) else {
      throw ArchiveUpdateError.checkFailed("entry names")
    }
    for (name, lines) in before where name != rawName {
      guard after[name]?.sorted() == lines.sorted() else {
        throw ArchiveUpdateError.checkFailed("an entry differs")
      }
    }
    guard let lines = after[rawName], lines.count == 1, let line = lines.first,
      let old = before[rawName]?.first
    else { throw ArchiveUpdateError.checkFailed("new entry") }
    let now = facts(line)
    var source: any ByteSource = try FileByteSource(url: file)
    let digest = Hex.lowercase([UInt8](try TarUpdater.digest(of: &source)))
    guard now["type"] == "file", now["size"] == String(source.position),
      now["mode"] == facts(old)["mode"]
    else { throw ArchiveUpdateError.checkFailed("new entry") }
    // An empty file is listed without a digest.
    guard source.position == 0 || now["sha256digest"] == digest else {
      throw ArchiveUpdateError.checkFailed("new entry's content")
    }
  }
}
