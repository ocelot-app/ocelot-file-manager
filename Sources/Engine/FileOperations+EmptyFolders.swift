import Foundation

extension FileOperations {
  /// Removes a folder that holds nothing but the system's own bookkeeping
  /// files, without the Trash. False, and the folder stays, when anything
  /// else is in it: `rmdir` refuses even what arrives at the last moment.
  public static func removeEmptyFolder(_ folder: URL) -> Bool {
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path),
      names.allSatisfy(OperationEngine.shellNoise.contains)
    else { return false }
    for name in names { unlink(folder.appendingPathComponent(name).path) }
    return rmdir(folder.path) == 0
  }
}
