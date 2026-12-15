import Foundation

/// A symbolic link `name` in `dir` pointing at `destination`, written as given
/// (relative or absolute).
func makeSymbolicLink(_ name: String, to destination: String, in dir: URL) throws -> URL {
  let url = dir.appendingPathComponent(name)
  try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: destination)
  return url
}

/// Every path under `root`, relative and sorted: a tree's shape, to compare
/// before and after an operation.
func treeSnapshot(_ root: URL) -> [String] {
  var result: [String] = []
  let prefix = root.standardizedFileURL.path + "/"
  if let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) {
    for case let url as URL in walker {
      result.append(String(url.standardizedFileURL.path.dropFirst(prefix.count)))
    }
  }
  return result.sorted()
}
