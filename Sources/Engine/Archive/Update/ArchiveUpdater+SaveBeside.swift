import Foundation

/// The changed file as a file of its own, for an archive that cannot take it.
/// It is built under a hidden name and renamed when it is whole: a copy cut
/// short by the end of the app must not carry the file's name.
extension ArchiveUpdater {
  /// A file made here, and what it was then: later saves may take its place
  /// only while it is still that file.
  public struct SavedCopy: Equatable, Sendable {
    public let file: URL
    let fingerprint: FSIdentity.Fingerprint
  }

  /// Copies the changed file into `folder` under the entry's name, or the
  /// next free "name 2" when that is taken; never over an existing item.
  public static func saveCopy(of file: URL, named name: String, in folder: URL) throws
    -> SavedCopy
  {
    let saved = try staged(file, in: folder) { copy in
      let wanted = folder.appendingPathComponent(name)
      var skipped = Set<String>()
      for _ in 0..<maxNameAttempts {
        let target = KeepBothNamer.uniqueURL(for: wanted, in: folder, isDirectory: false) {
          skipped.contains($0.lastPathComponent) || FSIdentity.exists($0)
        }
        switch FileCopier.placeExclusively(copy, at: target) {
        case 0: return target
        // The name was taken meanwhile.
        case EEXIST: skipped.insert(target.lastPathComponent)
        case let code: throw FileCopier.posixError(code, target)
        }
      }
      throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: wanted.path])
    }
    guard let saved else { throw CocoaError(.fileWriteUnknown) }
    return saved
  }

  /// Puts a later save in the place of `saved`. Nil, and nothing is
  /// touched, when that file is gone or anyone changed it.
  public static func replace(_ saved: SavedCopy, with file: URL) throws -> SavedCopy? {
    guard saved.fingerprint.stillMatches(saved.file) else { return nil }
    return try staged(file, in: saved.file.deletingLastPathComponent()) { copy in
      // Tags and comments the user gave the file stay with it.
      _ = copyfile(saved.file.path, copy.path, nil, copyfile_flags_t(COPYFILE_XATTR))
      guard saved.fingerprint.stillMatches(saved.file) else { return nil }
      guard rename(copy.path, saved.file.path) == 0 else {
        throw FileCopier.posixError(errno, saved.file)
      }
      return saved.file
    }
  }

  private static func staged(
    _ file: URL, in folder: URL, place: (URL) throws -> URL?
  ) throws -> SavedCopy? {
    let copy = folder.appendingPathComponent(StagingLedger.stagingName())
    let note = StagingLedger.note(copy)
    defer {
      unlink(copy.path)
      note.close()
    }
    try FileManager.default.copyItem(at: file, to: copy)
    // A locked file cannot be renamed, and its copy is locked too.
    lchflags(copy.path, 0)
    guard let target = try place(copy) else { return nil }
    guard let fingerprint = FSIdentity.Fingerprint.of(target) else {
      throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: target.path])
    }
    return SavedCopy(file: target, fingerprint: fingerprint)
  }

  /// Each attempt lost a race for a name; this many in a row is not a race.
  private static let maxNameAttempts = 100
}
