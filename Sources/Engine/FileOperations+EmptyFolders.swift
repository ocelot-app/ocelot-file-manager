import Foundation

extension FileOperations {
  /// Removes a folder that holds nothing but the system's own bookkeeping
  /// files, without the Trash. False, and the folder stays, when anything
  /// else is in it: `rmdir` refuses even what arrives at the last moment.
  public static func removeEmptyFolder(_ folder: URL) -> Bool {
    removalError(ofEmpty: folder) == nil
  }

  /// The same for a folder whose return is prepared (`EmptiedFolder`): the
  /// system's files go back when it has to stay. False when it is not empty
  /// any more; an error when macOS refuses to remove it. As in the Trash
  /// step, a folder macOS needs is never taken.
  public func remove(_ emptied: EmptiedFolder) throws -> Bool {
    try EssentialFolders.refuse([emptied.url])
    guard let code = Self.removalError(ofEmpty: emptied.url) else { return true }
    if code == ENOENT { return false }
    emptied.putNoiseBack()
    if code == ENOTEMPTY || code == EEXIST { return false }
    throw FileCopier.posixError(code, emptied.url)
  }

  /// Nil when the folder is gone; otherwise why it stays, as an errno.
  private static func removalError(ofEmpty folder: URL) -> Int32? {
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path),
      names.allSatisfy(OperationEngine.shellNoise.contains)
    else { return FSIdentity.exists(folder) ? ENOTEMPTY : ENOENT }
    for name in names { unlink(folder.appendingPathComponent(name).path) }
    return rmdir(folder.path) == 0 ? nil : errno
  }
}
