import Foundation

/// The planner's view of the disk: every name in each folder of a batch and
/// whether its volume tells letter case apart. Blocking; run off the main actor.
public enum BatchRenameFolders {
  /// By path, as `BatchRenameItem.parentPath` names them. A folder that
  /// cannot be listed is left out: the planner then sees no other names
  /// there, and a name taken after all is refused by the rename itself.
  public static func read(_ parentPaths: Set<String>) -> [String: BatchRenameFolder] {
    var folders: [String: BatchRenameFolder] = [:]
    for path in parentPaths {
      let url = URL(fileURLWithPath: path, isDirectory: true)
      let listed = DirectoryLoader.enumerable(url)
      guard let names = try? FileManager.default.contentsOfDirectory(atPath: listed.path) else {
        continue
      }
      let values = try? listed.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
      folders[path] = BatchRenameFolder(
        names: names, isCaseSensitive: values?.volumeSupportsCaseSensitiveNames ?? false)
    }
    return folders
  }
}
