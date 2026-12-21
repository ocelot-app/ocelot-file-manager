import AppKit
import Foundation
import UniformTypeIdentifiers

/// NSWorkspace file icons, cached by path. Lookups are cheap enough for table rows.
/// Settings ▸ File icons swaps in Ocelot's type icons for some files.
/// Archive entries have no file on disk: their icon comes from the type (or the
/// folder icon), and an archive root shows the archive file's own icon.
@MainActor
enum IconProvider {
  private static let cache: NSCache<NSString, NSImage> = {
    let cache = NSCache<NSString, NSImage>()
    cache.countLimit = 4_000
    return cache
  }()

  static func icon(for item: FileItem) -> NSImage {
    // NSWorkspace follows a link to draw its target: never for a target on a
    // network volume (it would wait for the server on the main thread).
    if let link = item.link, link.target == .remote {
      return NSWorkspace.shared.icon(for: link.kind == .alias ? .aliasFile : .symbolicLink)
    }
    if let typed = typeIcon(for: item) { return typed }
    if item.url.isFileURL {
      return icon(for: item.url, isFolder: item.isDirectory && !item.isPackage)
    }
    return item.isDirectory
      ? NSWorkspace.shared.icon(for: .folder)
      : icon(forExtension: (item.name as NSString).pathExtension)
  }

  /// `isFolder`, where the caller knows it, picks the icon of an item on a
  /// network volume, which is drawn without asking about the item itself.
  static func icon(for url: URL, isFolder: Bool? = nil) -> NSImage {
    if let location = ArchiveURL.location(of: url) {
      if location.isRoot { return icon(for: location.archiveFile) }
      // Inside an archive only the name is known: a dot suggests a file, otherwise a folder.
      let name = location.name
      return name.contains(".")
        ? icon(forExtension: (name as NSString).pathExtension)
        : NSWorkspace.shared.icon(for: .folder)
    }
    // An app's documents folder in iCloud Drive wears the app's icon, as iCloud Drive presents it.
    let shown = CloudDrive.container(ofAppFolder: url) ?? url
    let key = shown.path as NSString
    if let hit = cache.object(forKey: key) { return hit }
    // Asking the system about these folders reads their attributes, which
    // macOS answers with a privacy question: their type carries the same picture.
    if let guarded = guardedIcon(for: shown) {
      cache.setObject(guarded, forKey: key)
      return guarded
    }
    if isOnNetwork(shown) { return networkIcon(named: shown.lastPathComponent, isFolder: isFolder) }
    let image = NSWorkspace.shared.icon(forFile: shown.path)
    cache.setObject(image, forKey: key)
    return image
  }

  /// Where an item lives on a network volume. Tests swap in their own.
  static var isOnNetwork: (URL) -> Bool = { MountTable.shared.isNetwork($0) }

  /// The system draws an item's icon from the item's attributes, read on the
  /// main thread, and a server that stopped answering holds that read for
  /// minutes; a network item's icon comes from its kind and extension
  /// instead. Without a known kind, a name without an extension is a folder.
  private static func networkIcon(named name: String, isFolder: Bool?) -> NSImage {
    let ext = (name as NSString).pathExtension
    guard isFolder ?? ext.isEmpty else { return icon(forExtension: ext) }
    let key = "kind:folder" as NSString
    if let hit = cache.object(forKey: key) { return hit }
    let image = NSWorkspace.shared.icon(for: .folder)
    cache.setObject(image, forKey: key)
    return image
  }

  /// A protected Home folder or a network volume mounted in a listed folder:
  /// an icon from the type, never from the folder itself.
  private static func guardedIcon(for url: URL) -> NSImage? {
    let path = url.standardizedFileURL.path
    if MountTable.shared.networkMountPoint(for: url) == path {
      return NSWorkspace.shared.icon(for: .volume)
    }
    switch ProtectedFolders.icon(for: path, home: StandardLocations.home.path) {
    case .type(let identifier):
      return NSWorkspace.shared.icon(for: UTType(identifier) ?? .folder)
    case .trash:
      return NSImage(named: NSImage.trashEmptyName) ?? NSWorkspace.shared.icon(for: .folder)
    case nil:
      return nil
    }
  }

  // MARK: File-type icons

  /// The settings' mode, read once per change (not per row).
  private static var mode = AppSettings.fileIcons
  /// Whether some app on this Mac opens a type, by type identifier: for a type
  /// no app claims the system's icon is a blank page.
  private static var handled: [String: Bool] = [:]
  /// Files that carry their own custom icon (it always wins), by path. Capped
  /// like the icon cache: one entry per file ever drawn otherwise.
  private static let customIconCache: NSCache<NSString, NSNumber> = {
    let cache = NSCache<NSString, NSNumber>()
    cache.countLimit = 4_000
    return cache
  }()

  /// Settings may have changed: when the icon mode did, it is taken over and
  /// every icon is looked up again. True when it changed (views then redraw
  /// their icons).
  @discardableResult
  static func adoptIconModeIfChanged() -> Bool {
    guard AppSettings.fileIcons != mode else { return false }
    mode = AppSettings.fileIcons
    cache.removeAllObjects()
    return true
  }

  /// An icon changed on disk (a custom icon set, removed or undone).
  static func forget(_ url: URL) {
    cache.removeObject(forKey: url.path as NSString)
    customIconCache.removeObject(forKey: url.path as NSString)
  }

  static func forgetAll() {
    cache.removeAllObjects()
    customIconCache.removeAllObjects()
  }

  /// Ocelot's type icon for `item`, or nil for the system's.
  private static func typeIcon(for item: FileItem) -> NSImage? {
    guard mode != .system, !item.isDirectory, !item.isPackage, item.link == nil else { return nil }
    let info = FileTypeCatalog.info(
      fileExtension: (item.name as NSString).pathExtension,
      contentType: item.contentTypeIdentifier)
    guard usesTypeIcon(mode: mode, category: info.category, hasHandler: { hasHandler(item) }) else {
      return nil
    }
    if item.url.isFileURL, hasCustomIcon(item.url) { return nil }
    return TypeIconRenderer.icon(for: info)
  }

  /// The rule, without AppKit: By type always; Mixed for developer files and
  /// types no app claims (asked only when the category alone does not decide).
  nonisolated static func usesTypeIcon(
    mode: AppSettings.FileIconMode, category: FileTypeCategory,
    hasHandler: () -> Bool
  ) -> Bool {
    switch mode {
    case .system: return false
    case .byType: return true
    case .mixed: return category.replacedInMixed || !hasHandler()
    }
  }

  private static func hasHandler(_ item: FileItem) -> Bool {
    let ext = (item.name as NSString).pathExtension
    guard
      let type = item.contentTypeIdentifier.flatMap(UTType.init) ?? UTType(filenameExtension: ext)
    else { return false }
    if let known = handled[type.identifier] { return known }
    let answer = NSWorkspace.shared.urlForApplication(toOpen: type) != nil
    handled[type.identifier] = answer
    return answer
  }

  /// One extended-attribute read per file, cached; only for files that would
  /// otherwise get a type icon. Never on a network volume: the read runs on
  /// the main thread (rows are drawn there) and waits for the server — such
  /// files get the type icon even when they carry their own.
  private static func hasCustomIcon(_ url: URL) -> Bool {
    let key = url.path as NSString
    if let known = customIconCache.object(forKey: key) { return known.boolValue }
    if isOnNetwork(url) { return false }
    let answer = CustomIcons.hasCustomIcon(url)
    customIconCache.setObject(NSNumber(value: answer), forKey: key)
    return answer
  }

  static func icon(forExtension ext: String) -> NSImage {
    let key = "ext:\(ext.lowercased())" as NSString
    if let hit = cache.object(forKey: key) { return hit }
    let image = NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data)
    cache.setObject(image, forKey: key)
    return image
  }
}
