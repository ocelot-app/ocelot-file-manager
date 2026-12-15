import AppKit

/// Files, folders and disks as AppleScript sees them, by the terms and codes
/// scripts written for the system's file manager use. A wrapper is made per
/// access and identified by its path; what it shows comes from the listing
/// of a pane showing its folder, else from one bounded look at the disk
/// (ScriptFileSystem). The dictionary's "item" is AppKit's own base class, so
/// the classes here are container, folder, disk and file.
@MainActor
@objc(OcelotScriptableItem)
class ScriptableItem: NSObject {
  let url: URL
  /// The entry as listed, or as read on first need.
  private var entry: FileItem?
  private var entryRead = false

  init(url: URL, entry: FileItem?) {
    self.url = url
    self.entry = entry
    self.entryRead = entry != nil
  }

  /// The wrapper for a listed entry: a disk, a folder (links to folders too) or a file.
  static func make(_ entry: FileItem) -> ScriptableItem {
    if HFSPath.isVolumeRoot(entry.url.path) { return ScriptableDisk(url: entry.url, entry: entry) }
    if isFolderEntry(entry) { return ScriptableFolder(url: entry.url, entry: entry) }
    return ScriptableFile(url: entry.url, entry: entry)
  }

  /// A folder known to be one (a pane's folder, Home, a parent): no disk access.
  static func folder(_ url: URL) -> ScriptableContainer {
    if HFSPath.isVolumeRoot(url.path) { return ScriptableDisk(url: url, entry: nil) }
    return ScriptableFolder(url: url, entry: nil)
  }

  /// Whatever is at `url`, read from disk; nil when nothing is there.
  static func read(_ url: URL) throws -> ScriptableItem? {
    try ScriptFileSystem.item(at: url).map(make)
  }

  /// Packages (apps, bundles) are files here, as everywhere in the app.
  static func isFolderEntry(_ entry: FileItem) -> Bool { entry.sortsAsFolder }

  var isFolder: Bool { self is ScriptableContainer }

  var fileEntry: FileItem? {
    if !entryRead {
      entryRead = true
      entry = try? ScriptFileSystem.item(at: url)
    }
    return entry
  }

  // MARK: Properties

  /// The name as scripts write it: a colon in a file's name is a slash there.
  @objc var name: String {
    ScriptName.scripted(fromPOSIX: url.lastPathComponent)
  }

  @objc var nameExtension: String { url.pathExtension }
  @objc var kind: String? { fileEntry?.kindDescription }
  /// Files only: a folder's size is not measured for a script.
  @objc var size: NSNumber? {
    guard !isFolder, let size = fileEntry?.size else { return nil }
    return NSNumber(value: size)
  }
  @objc var creationDate: Date? { fileEntry?.created }
  @objc var modificationDate: Date? { fileEntry?.modified }
  @objc var urlText: String { URL(fileURLWithPath: url.path, isDirectory: isFolder).absoluteString }

  /// The folder or disk this item is in; nil for a disk.
  @objc var parentContainer: ScriptableContainer? {
    guard !HFSPath.isVolumeRoot(url.path) else { return nil }
    return ScriptableItem.folder(url.deletingLastPathComponent())
  }

  /// The key the item's container lists it under, for its reference.
  var elementKey: String { "scriptItems" }

  /// `file "a.txt" of folder "Documents" of folder "me" of folder "Users" of startup disk`.
  override var objectSpecifier: NSScriptObjectSpecifier? {
    guard let parent = parentContainer,
      let parentClass = NSScriptClassDescription(for: type(of: parent))
    else { return nil }
    return NSNameSpecifier(
      containerClassDescription: parentClass, containerSpecifier: parent.objectSpecifier,
      key: elementKey, name: name)
  }
}

@MainActor
@objc(OcelotScriptableFile)
final class ScriptableFile: ScriptableItem {
  override var elementKey: String { "scriptFiles" }
}

/// Folders and disks: they hold items.
@MainActor
@objc(OcelotScriptableContainer)
class ScriptableContainer: ScriptableItem {
  /// A pane's listing when one shows this folder (what the user sees, in its
  /// order), else the folder read from disk, sorted by name.
  private var entries: [FileItem] {
    if let pane = ScriptingContext.loadedPane(showing: url) { return pane.items }
    do {
      return try ScriptFileSystem.listing(of: url)
    } catch {
      NSScriptCommand.current()?.setScriptError(ScriptingContext.Failure.from(error))
      return []
    }
  }

  @objc var scriptItems: [ScriptableItem] { entries.map(ScriptableItem.make) }
  @objc var scriptFolders: [ScriptableItem] {
    entries.filter(ScriptableItem.isFolderEntry).map(ScriptableItem.make)
  }
  @objc var scriptFiles: [ScriptableItem] {
    entries.filter { !ScriptableItem.isFolderEntry($0) }.map(ScriptableItem.make)
  }

  @objc(valueInScriptItemsWithName:)
  func item(named name: String) -> ScriptableItem? { child(named: name).map(ScriptableItem.make) }

  @objc(valueInScriptFoldersWithName:)
  func folder(named name: String) -> ScriptableItem? {
    // Any directory, packages too: a path inside an app goes through it.
    guard let entry = child(named: name), entry.isDirectory || entry.isLinkToFolder else {
      return nil
    }
    return ScriptableFolder(url: entry.url, entry: entry)
  }

  @objc(valueInScriptFilesWithName:)
  func file(named name: String) -> ScriptableItem? {
    guard let entry = child(named: name), !ScriptableItem.isFolderEntry(entry) else { return nil }
    return ScriptableItem.make(entry)
  }

  /// One entry by name: from the pane's listing when there is one, else one stat.
  private func child(named name: String) -> FileItem? {
    guard let component = ScriptName.posixComponent(fromScripted: name) else { return nil }
    let childURL = url.appendingPathComponent(component)
    if let pane = ScriptingContext.loadedPane(showing: url) {
      return pane.item(withID: childURL.path)
    }
    do {
      return try ScriptFileSystem.item(at: childURL)
    } catch {
      NSScriptCommand.current()?.setScriptError(ScriptingContext.Failure.from(error))
      return nil
    }
  }
}

@MainActor
@objc(OcelotScriptableFolder)
final class ScriptableFolder: ScriptableContainer {
  override var elementKey: String { "scriptFolders" }
}

/// The startup disk or a volume in /Volumes, named by its folder there.
@MainActor
@objc(OcelotScriptableDisk)
final class ScriptableDisk: ScriptableContainer {
  var isStartupDisk: Bool { url.path == "/" }

  override var name: String {
    isStartupDisk ? ScriptFileSystem.startupDiskName : super.name
  }

  override var nameExtension: String { "" }

  override var objectSpecifier: NSScriptObjectSpecifier? {
    guard let application = NSScriptClassDescription(for: NSApplication.self) else { return nil }
    if isStartupDisk {
      return NSPropertySpecifier(
        containerClassDescription: application, containerSpecifier: nil, key: "scriptStartupDisk")
    }
    return NSNameSpecifier(
      containerClassDescription: application, containerSpecifier: nil, key: "scriptDisks",
      name: name)
  }
}

/// Names as scripts write them and as the disk stores them: a slash shown in
/// a name is a colon on disk, and the other way round.
enum ScriptName {
  static func scripted(fromPOSIX component: String) -> String {
    component.replacingOccurrences(of: ":", with: "/")
  }

  /// Nil for a name that would leave the folder or name nothing.
  static func posixComponent(fromScripted name: String) -> String? {
    let component = name.replacingOccurrences(of: "/", with: ":")
    guard !component.isEmpty, component != ".", component != "..", !component.contains("\0")
    else { return nil }
    return component
  }
}
