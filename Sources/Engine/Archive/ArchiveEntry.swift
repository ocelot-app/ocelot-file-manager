import Foundation
import UniformTypeIdentifiers

/// One entry of an archive as the readers report it. `path` is normalized by
/// `ArchiveIndex` (`a/b/c`, never a leading or trailing slash).
public struct ArchiveEntry: Hashable, Sendable {
  /// How a backend finds the entry's bytes again.
  public enum Locator: Hashable, Sendable {
    /// Offset of the local file header; `method` 0 = stored, 8 = deflate, 99 = WinZip AES.
    /// `dosTime` is the header's raw field: ZipCrypto's check byte is built from it.
    case zip(
      localHeaderOffset: UInt64, method: UInt16, flags: UInt16, crc32: UInt32,
      compressedSize: UInt64, dosTime: UInt16)
    /// Byte offset of the data in the (decompressed) tar stream.
    case tar(dataOffset: UInt64)
    /// The name exactly as the tool printed it (byte-exact, used on the command line).
    case tool(rawName: String)
  }

  public enum Special: Hashable, Sendable {
    /// A symbolic or a hard link.
    case link
    /// A pipe, a socket or a device.
    case device
  }

  public let path: String
  public let isDirectory: Bool
  public let size: Int64
  public let modified: Date?
  public let isEncrypted: Bool
  /// False for compression methods or entry kinds no backend can extract (symlinks, devices, bzip2 in zip…).
  public let isExtractable: Bool
  public let locator: Locator

  public init(
    path: String, isDirectory: Bool, size: Int64, modified: Date?,
    isEncrypted: Bool = false, isExtractable: Bool = true, locator: Locator
  ) {
    self.path = path
    self.isDirectory = isDirectory
    self.size = size
    self.modified = modified
    self.isEncrypted = isEncrypted
    self.isExtractable = isExtractable
    self.locator = locator
  }

  /// WinZip AES strength (1 = 128, 2 = 192, 3 = 256 bits), read from the extra field; nil for other entries.
  public var aesStrength: UInt8?
  /// A symbolic link (zip entries made on Unix or macOS); never extracted.
  public var isSymbolicLink = false
  /// What the entry is when it is neither a file nor a folder: listed, but
  /// with nothing in it to extract as a file.
  public var special: Special?
  /// A file its owner may execute, as the archive records it (zip, Unix or macOS hosts).
  public var isExecutable = false

  public var name: String { String(path.split(separator: "/").last ?? "") }
  public var parentPath: String { path.split(separator: "/").dropLast().joined(separator: "/") }

  /// Declared sizes are the archive's claim and may each be near `Int64.max`:
  /// the total saturates instead of trapping.
  public static func totalFileSize<S: Sequence>(of entries: S) -> Int64
  where S.Element == ArchiveEntry {
    entries.reduce(Int64(0)) { total, entry in
      guard !entry.isDirectory else { return total }
      let (sum, overflowed) = total.addingReportingOverflow(entry.size)
      return overflowed ? Int64.max : sum
    }
  }

  public func with(
    path: String? = nil, isDirectory: Bool? = nil, locator: Locator? = nil
  ) -> ArchiveEntry {
    var copy = ArchiveEntry(
      path: path ?? self.path, isDirectory: isDirectory ?? self.isDirectory, size: size,
      modified: modified, isEncrypted: isEncrypted, isExtractable: isExtractable,
      locator: locator ?? self.locator)
    copy.aesStrength = aesStrength
    copy.isSymbolicLink = isSymbolicLink
    copy.special = special
    copy.isExecutable = isExecutable
    return copy
  }
}

/// Container format, decided by magic bytes (the extension only helps when the
/// file is too short to tell). Decides which reader opens the archive.
public enum ArchiveFormat: String, Sendable, CaseIterable {
  case zip, tar, tarGzip, tarXz, tarBzip2, sevenZip, rar, other

  public enum Backend: Sendable { case zip, tar, tool }

  public var backend: Backend {
    switch self {
    case .zip: return .zip
    case .tar, .tarGzip, .tarXz: return .tar
    case .tarBzip2, .sevenZip, .rar, .other: return .tool
    }
  }

  /// Extensions Ocelot enters as folders. Plain `.gz`/`.xz`/`.bz2` are single
  /// compressed files, not archives, unless the name says `.tar.gz` and friends.
  public static let enterableExtensions: Set<String> = [
    "zip", "jar", "war", "tar", "tgz", "tar.gz", "txz", "tar.xz", "tbz", "tbz2", "tar.bz2",
    "7z", "rar", "cpio", "xar", "iso",
  ]

  /// True when a file with this name (and optional UTI) can be entered.
  public static func isSupportedArchive(name: String, contentTypeIdentifier: String?) -> Bool {
    let lower = name.lowercased()
    let doubleExtension = lower.split(separator: ".").suffix(2).joined(separator: ".")
    let singleExtension = String(lower.split(separator: ".").last ?? "")
    if lower.split(separator: ".").count >= 3, enterableExtensions.contains(doubleExtension) {
      return true
    }
    guard enterableExtensions.contains(singleExtension) else { return false }
    // The UTI, when known, must agree (a ".zip" folder-package or a mislabeled file is not an archive).
    if let identifier = contentTypeIdentifier, let type = UTType(identifier) {
      return type.conforms(to: .archive) || type.conforms(to: .zip)
    }
    return true
  }

  /// Magic bytes first, extension second.
  public static func detect(fileURL: URL) throws -> ArchiveFormat {
    let handle = try FileHandle(forReadingFrom: fileURL)
    defer { try? handle.close() }
    let head = try handle.read(upToCount: 512 + 8) ?? Data()
    if let byMagic = detect(head: head) { return byMagic }
    return byExtension(fileURL.lastPathComponent)
  }

  static func detect(head: Data) -> ArchiveFormat? {
    let bytes = [UInt8](head.prefix(8))
    func starts(_ magic: [UInt8]) -> Bool {
      bytes.count >= magic.count && Array(bytes.prefix(magic.count)) == magic
    }
    if starts([0x50, 0x4B, 0x03, 0x04]) || starts([0x50, 0x4B, 0x05, 0x06])
      || starts([0x50, 0x4B, 0x07, 0x08])
    {
      return .zip
    }
    if starts([0x1F, 0x8B]) { return .tarGzip }
    if starts([0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]) { return .tarXz }
    if starts([0x42, 0x5A, 0x68]) { return .tarBzip2 }
    if starts([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]) { return .sevenZip }
    if starts([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07]) { return .rar }
    if head.count >= 262, head[257..<262] == Data("ustar".utf8) { return .tar }
    return nil
  }

  /// Short format name for Properties ("ZIP", "TAR.GZ", "7-Zip", "ISO"…),
  /// decided by the file name alone — no disk access, safe on the main actor.
  public static func displayName(forName name: String) -> String {
    switch byExtension(name) {
    case .tarGzip: return "TAR.GZ"
    case .tarXz: return "TAR.XZ"
    case .tarBzip2: return "TAR.BZ2"
    case .sevenZip: return "7-Zip"
    case .zip, .tar, .rar, .other:
      // ZIP, JAR, WAR, TAR, RAR, CPIO, XAR, ISO
      let ext = (name as NSString).pathExtension.uppercased()
      return ext.isEmpty ? String(localized: "Archive") : ext
    }
  }

  static func byExtension(_ name: String) -> ArchiveFormat {
    let lower = name.lowercased()
    if lower.hasSuffix(".tar.gz") || lower.hasSuffix(".tgz") { return .tarGzip }
    if lower.hasSuffix(".tar.xz") || lower.hasSuffix(".txz") { return .tarXz }
    if lower.hasSuffix(".tar.bz2") || lower.hasSuffix(".tbz2") || lower.hasSuffix(".tbz") {
      return .tarBzip2
    }
    if lower.hasSuffix(".tar") { return .tar }
    if lower.hasSuffix(".zip") || lower.hasSuffix(".jar") || lower.hasSuffix(".war") { return .zip }
    if lower.hasSuffix(".7z") { return .sevenZip }
    if lower.hasSuffix(".rar") { return .rar }
    return .other
  }
}

public enum ArchiveReadError: Error, Equatable, Sendable {
  /// The file is not an archive this reader understands (bad magic, bad header).
  case corrupt(String)
  case truncated
  /// A zip entry's compression method or an entry kind no backend extracts.
  case unsupportedEntry(String)
  /// ZipCrypto / AES entry and no password was given.
  case passwordRequired
  case wrongPassword
  /// 7z / rar encryption: detected but not supported.
  case encryptedUnsupported
  /// The declared size, CRC or authentication code did not match what was extracted.
  case integrity(String)
  case toolFailed(status: Int32, message: String)
  case timedOut
  /// An entry grew past its listed size until only the reserve was left
  /// on the startup disk (`StartupDiskReserve`).
  case wouldFillStartupDisk
}
