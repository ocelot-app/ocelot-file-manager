import Foundation

/// Puts a plugin the user picked, a folder or a zip, into the Plugins folder
/// (Settings ▸ Plugins ▸ Install Plugin…). Everything is staged in a hidden
/// folder inside Plugins, which the scan skips, and checked there: what was
/// checked is what will run. One rename then puts it in place, so the scan
/// never sees half a plugin.
enum PluginInstaller {
  /// A plugin is a manifest, scripts and a few assets; a checkout with its
  /// dependencies is not one.
  static let maxFiles = 1_000
  /// Room for a built process plugin with its own runtime linked in.
  static let maxBytes: Int64 = 64 * 1_024 * 1_024
  /// Deeper than any plugin layout; stops a crafted tree from nesting on and on.
  static let maxDepth = 16
  static let stagingPrefix = ".installing-"
  static let limits = ZipUnpacker.Limits(maxFiles: maxFiles, maxBytes: maxBytes, maxDepth: maxDepth)

  /// A plugin copied into a hidden folder of Plugins; `root` holds its manifest.
  struct Staged: Sendable {
    let folder: URL
    let root: URL
  }

  enum Failure: Error, Equatable {
    case link(String)
    case unsupported(String)
    case tooManyFiles
    case tooLarge
    case tooDeep(String)
    case noManifest
    case alreadyInPlugins
    case couldNotReplace(String)
  }

  /// Hidden names and the resource forks a Mac adds to zips are not part of
  /// a plugin: they are left out, not refused.
  static func keeps(_ path: String) -> Bool {
    let components = path.split(separator: "/")
    if components.first == "__MACOSX" { return false }
    return !components.contains { $0.hasPrefix(".") }
  }

  // MARK: Staging

  /// Copies a folder or unpacks a zip into a new hidden folder of `plugins`.
  /// Nothing is left behind when it throws or is cancelled. Staging folders
  /// of earlier installs that never finished (the app quit half-way) go first:
  /// one install waits at a time.
  static func stage(_ source: URL, in plugins: URL) async throws -> Staged {
    let fm = FileManager.default
    try fm.createDirectory(at: plugins, withIntermediateDirectories: true)
    removeLeftovers(in: plugins)
    let staging = plugins.appendingPathComponent(
      stagingPrefix + UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: staging, withIntermediateDirectories: false)
    do {
      let values = try source.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
      if values.isSymbolicLink == true { throw Failure.link(source.lastPathComponent) }
      if values.isDirectory == true {
        try checkOutside(source, plugins: plugins)
        var budget = Budget()
        try copyTree(from: source, to: staging, path: [], budget: &budget)
      } else {
        try ZipUnpacker.unpack(source, into: staging, limits: limits, keeps: keeps)
      }
      // A file swapped for a link while it was copied is caught here.
      try verifyTree(staging)
      guard let root = findRoot(in: staging) else { throw Failure.noManifest }
      return Staged(folder: staging, root: root)
    } catch {
      discard(staging, in: plugins)
      throw error
    }
  }

  /// Copying the Plugins folder into itself, or a plugin already in it, is a
  /// mistake with no good outcome.
  private static func checkOutside(_ source: URL, plugins: URL) throws {
    let from = source.resolvingSymlinksInPath().standardizedFileURL.pathComponents
    let into = plugins.resolvingSymlinksInPath().standardizedFileURL.pathComponents
    if from.starts(with: into) || into.starts(with: from) { throw Failure.alreadyInPlugins }
  }

  private struct Budget {
    var files = 0
    var bytes: Int64 = 0
  }

  private static let treeKeys: Set<URLResourceKey> = [
    .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
  ]

  /// Regular files and folders only, checked against the limits as they go.
  private static func copyTree(
    from source: URL, to destination: URL, path: [String], budget: inout Budget
  ) throws {
    let fm = FileManager.default
    let children = try fm.contentsOfDirectory(
      at: source, includingPropertiesForKeys: Array(treeKeys))
    for child in children {
      try Task.checkCancellation()
      let childPath = path + [child.lastPathComponent]
      let shown = childPath.joined(separator: "/")
      guard keeps(shown) else { continue }
      guard childPath.count <= maxDepth else { throw Failure.tooDeep(shown) }
      let values = try child.resourceValues(forKeys: treeKeys)
      let target = destination.appendingPathComponent(child.lastPathComponent)
      if values.isSymbolicLink == true { throw Failure.link(shown) }
      if values.isDirectory == true {
        try fm.createDirectory(at: target, withIntermediateDirectories: false)
        try copyTree(from: child, to: target, path: childPath, budget: &budget)
      } else if values.isRegularFile == true {
        budget.files += 1
        budget.bytes += Int64(values.fileSize ?? 0)
        guard budget.files <= maxFiles else { throw Failure.tooManyFiles }
        guard budget.bytes <= maxBytes else { throw Failure.tooLarge }
        try fm.copyItem(at: child, to: target)
        try normalizePermissions(of: target)
      } else {
        throw Failure.unsupported(shown)
      }
    }
  }

  /// `rw-r--r--`, or `rwxr-xr-x` when the owner could execute it: setuid,
  /// setgid and sticky bits never come along.
  private static func normalizePermissions(of file: URL) throws {
    let fm = FileManager.default
    let mode = (try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int) ?? 0
    let executable = mode & ZipUnpacker.ownerExecute != 0
    try fm.setAttributes(
      [.posixPermissions: executable ? ZipUnpacker.executableMode : ZipUnpacker.fileMode],
      ofItemAtPath: file.path)
  }

  private static func verifyTree(_ folder: URL) throws {
    let items = FileManager.default.enumerator(
      at: folder, includingPropertiesForKeys: Array(treeKeys))
    while let item = items?.nextObject() as? URL {
      let values = try item.resourceValues(forKeys: treeKeys)
      if values.isSymbolicLink == true { throw Failure.link(item.lastPathComponent) }
      guard values.isDirectory == true || values.isRegularFile == true else {
        throw Failure.unsupported(item.lastPathComponent)
      }
    }
  }

  /// The manifest sits at the top, or in the only folder at the top: a zip
  /// made from the plugin's folder holds that folder.
  static func findRoot(in staging: URL) -> URL? {
    let fm = FileManager.default
    if fm.fileExists(atPath: staging.appendingPathComponent("manifest.json").path) {
      return staging
    }
    let folders =
      ((try? fm.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)) ?? [])
      .filter { url in (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
    guard folders.count == 1, let only = folders.first,
      fm.fileExists(atPath: only.appendingPathComponent("manifest.json").path)
    else { return nil }
    return only
  }

  // MARK: Commit

  /// Moves the replaced plugins' folders to the Trash, then the staged plugin
  /// into `plugins`, named by its id (a keep-both name when something else
  /// holds that name). When the move fails the replaced folders come back.
  static func commit(_ staged: Staged, id: String, replacing: [URL], in plugins: URL) async throws
    -> URL
  {
    let operations = FileOperations()
    let trashed = try trash(replacing, with: operations)
    let fm = FileManager.default
    let target = KeepBothNamer.uniqueURL(
      for: plugins.appendingPathComponent(id, isDirectory: true), in: plugins, isDirectory: true,
      existsCheck: { url in fm.fileExists(atPath: url.path) })
    do {
      try fm.moveItem(at: staged.root, to: target)
    } catch {
      restore(trashed, into: plugins, with: operations)
      throw error
    }
    discard(staged.folder, in: plugins)
    return target
  }

  private static func trash(_ folders: [URL], with operations: FileOperations) throws
    -> [TrashRecord]
  {
    guard !folders.isEmpty else { return [] }
    do {
      return try operations.trash(folders)
    } catch FileOperationError.partialTrash(let done, _, let reason) {
      restore(done, into: folders[0].deletingLastPathComponent(), with: operations)
      throw Failure.couldNotReplace(reason)
    } catch FileOperationError.untrashable(let done, _) {
      restore(done, into: folders[0].deletingLastPathComponent(), with: operations)
      throw Failure.couldNotReplace(
        String(localized: "The installed version cannot be moved to the Trash."))
    }
  }

  private static func restore(
    _ records: [TrashRecord], into plugins: URL, with operations: FileOperations
  ) {
    for record in records {
      _ = try? operations.moveItem(
        record.trashed, into: plugins, preferredName: record.original.lastPathComponent)
    }
  }

  // MARK: Cleanup

  /// Only a staging folder of ours, directly in `plugins`, is ever removed.
  static func discard(_ folder: URL, in plugins: URL) {
    guard folder.lastPathComponent.hasPrefix(stagingPrefix),
      folder.deletingLastPathComponent().standardizedFileURL == plugins.standardizedFileURL
    else { return }
    try? FileManager.default.removeItem(at: folder)
  }

  /// `discard` off the main actor, for callers on it.
  static func discardInBackground(_ folder: URL, in plugins: URL) async {
    discard(folder, in: plugins)
  }

  static func removeLeftovers(in plugins: URL) {
    let entries =
      (try? FileManager.default.contentsOfDirectory(
        at: plugins, includingPropertiesForKeys: nil)) ?? []
    for entry in entries where entry.lastPathComponent.hasPrefix(stagingPrefix) {
      discard(entry, in: plugins)
    }
  }
}

extension PluginInstaller.Failure: LocalizedError {
  var errorDescription: String? {
    switch self {
    case .link(let path):
      return String(localized: "The plugin holds a link: “\(NameDirection.isolated(path))”.")
    case .unsupported(let path):
      return String(
        localized: "The plugin holds an item that is not a file: “\(NameDirection.isolated(path))”."
      )
    case .tooManyFiles:
      return String(localized: "The plugin holds more than \(PluginInstaller.maxFiles) files.")
    case .tooLarge:
      let size = ByteCountFormatter.string(
        fromByteCount: PluginInstaller.maxBytes, countStyle: .file)
      return String(localized: "The plugin is larger than \(size).")
    case .tooDeep(let path):
      return String(
        localized: "The plugin nests folders too deeply: “\(NameDirection.isolated(path))”.")
    case .noManifest:
      return String(
        localized:
          "No manifest.json at the top of the plugin, or in the only folder there.")
    case .alreadyInPlugins:
      return String(localized: "This folder is already in the Plugins folder.")
    case .couldNotReplace(let reason):
      return String(localized: "The installed version could not be replaced. \(reason)")
    }
  }
}
