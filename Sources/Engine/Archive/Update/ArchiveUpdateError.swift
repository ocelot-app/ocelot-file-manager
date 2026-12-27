import Foundation

/// Why an archive was not updated. In every case the old archive is as it
/// was and nothing is left beside it.
public enum ArchiveUpdateError: Error, Equatable, Sendable {
  /// Moved, renamed, deleted, or on a disk that is not connected.
  case archiveMissing
  /// The file refuses writes, or is locked.
  case readOnlyArchive
  case readOnlyFolder
  /// An entry of the archive is encrypted: a plain file is never added to it.
  case encrypted
  /// A signed jar: any change makes its signature invalid, and Java then
  /// refuses the archive.
  case signed
  /// No safe writer for this format; the value is the format's short name.
  case formatNotWritable(String)
  /// The entry in the archive is not the one the file was extracted from.
  case entryChanged
  /// The archive was written by someone else while the new one was built.
  case archiveChangedMeanwhile
  case duplicateName
  /// A structure the writer does not keep; the value names it (in English, for a report).
  case unsupported(String)
  case noSpace(SpaceShortfall)
  /// The new archive was built but is not what it must be.
  case checkFailed(String)
  case toolFailed(String)
}

extension ArchiveUpdateError: LocalizedError {
  public var errorDescription: String? {
    switch self {
    case .archiveMissing: return String(localized: "The archive is no longer available.")
    case .readOnlyArchive: return String(localized: "The archive is read-only.")
    case .readOnlyFolder: return String(localized: "The archive’s folder is read-only.")
    case .encrypted: return String(localized: "The archive is protected with a password.")
    case .signed:
      return String(
        localized: "The archive is signed, and an update would make its signature invalid.")
    case .formatNotWritable(let format):
      return String(localized: "Ocelot cannot write \(format) archives.")
    case .entryChanged, .archiveChangedMeanwhile:
      return String(localized: "The archive was changed after the file was opened.")
    case .duplicateName: return Self.structure("two items with one name")
    case .unsupported(let detail): return Self.structure(detail)
    // Worded where the sizes are formatted (`ErrorText`), with the disk and both sizes.
    case .noSpace: return nil
    case .checkFailed(let detail):
      return String(
        localized: "The new archive did not pass its check (\(detail)), so the old one was kept.")
    case .toolFailed(let message):
      return String(localized: "The system’s archiver failed: \(message)")
    }
  }
}

extension ArchiveUpdateError {
  /// `detail` names the structure for a report, in English: a user can do
  /// nothing about it but save the file elsewhere.
  private static func structure(_ detail: String) -> String {
    String(localized: "Ocelot cannot write an archive of this structure (\(detail)).")
  }
}

/// What an entry was when its file was extracted: enough to tell, later,
/// whether the archive still holds that same entry.
public struct ArchiveEntryMark: Codable, Equatable, Sendable {
  public let size: Int64
  /// Seconds since 1970; nil for an entry without a date.
  public let modified: Double?
  /// Zip only: the checksum of the entry's bytes.
  public let crc32: UInt32?

  public init(size: Int64, modified: Double?, crc32: UInt32?) {
    self.size = size
    self.modified = modified
    self.crc32 = crc32
  }

  public init(_ entry: ArchiveEntry) {
    var crc: UInt32?
    if case .zip(_, _, _, let value, _, _) = entry.locator { crc = value }
    self.init(size: entry.size, modified: entry.modified?.timeIntervalSince1970, crc32: crc)
  }

  /// A zip holds local times without a zone: the date it gives moves when
  /// the Mac's time zone does, so with a checksum the date is left out.
  public func isSameEntry(as other: ArchiveEntryMark) -> Bool {
    guard size == other.size, crc32 == other.crc32 else { return false }
    return crc32 != nil || modified == other.modified
  }
}
