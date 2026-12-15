import Foundation

/// What extraction itself does not give a file: the execute bit the archive
/// records, and the archive's quarantine mark (`QuarantineMark`). The mark
/// matters more: without it an app or a disk image taken out of a download
/// opens without Gatekeeper's check, and an app that runs because its bit
/// came back must still be checked. So the two are set together, in one run.
extension ArchiveMaterializer {
  /// For the files this run wrote and the folders it was asked for: each
  /// executable entry gets `rwxr-xr-x`, and when the archive is marked,
  /// every file and every folder above it in the extraction folder gets the
  /// mark. A failure throws, so no file is handed out without what it lacks.
  func applyOrigin(
    files: [ArchiveEntry], folders: [ArchiveEntry], in opened: ArchiveIndexCache.Opened
  ) throws {
    for file in files where file.isExecutable {
      try FileManager.default.setAttributes(
        [.posixPermissions: ZipUnpacker.executableMode],
        ofItemAtPath: localURL(for: file, in: opened).path)
    }
    guard let mark = try QuarantineMark.properties(of: opened.archiveFile) else { return }
    let root = folder(for: opened)
    for path in Self.pathsToMark(files + folders) {
      try QuarantineMark.put(mark, on: root.appendingPathComponent(path))
    }
  }

  /// Each entry's path and the paths of the folders above it, once each,
  /// in no particular order: an app is a folder, and Gatekeeper reads the
  /// mark on the app itself.
  static func pathsToMark(_ entries: [ArchiveEntry]) -> Set<String> {
    var paths = Set<String>()
    for entry in entries {
      var components = entry.path.split(separator: "/")
      // A path already in the set brought its folders in with it.
      while !components.isEmpty, paths.insert(components.joined(separator: "/")).inserted {
        components.removeLast()
      }
    }
    return paths
  }
}
