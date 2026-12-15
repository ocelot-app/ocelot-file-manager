import Foundation

/// iCloud Drive as the user sees it: the user's own files
/// (`~/Library/Mobile Documents/com~apple~CloudDocs`) plus one folder per app
/// that keeps documents in iCloud — Numbers, Pages, Shortcuts…
/// Those live in the app's own container, `Mobile Documents/<container>/Documents`;
/// iCloud Drive presents them under the app's name, and so does the listing.
/// A container without a `Documents` folder is the app's private data: never listed.
public enum CloudDrive {
  public static var mobileDocuments: URL {
    StandardLocations.home.appendingPathComponent("Library/Mobile Documents", isDirectory: true)
  }

  public static var drive: URL {
    mobileDocuments.appendingPathComponent("com~apple~CloudDocs", isDirectory: true)
  }

  static let documentsName = "Documents"

  /// Settings ▸ Sidebar can hide the apps' folders (`AppSettings.Key.cloudAppFolders`).
  /// Lock-protected: listings read it from background tasks.
  public static var listsAppFolders: Bool {
    get {
      appFoldersLock.lock()
      defer { appFoldersLock.unlock() }
      return appFoldersShown
    }
    set {
      appFoldersLock.lock()
      appFoldersShown = newValue
      appFoldersLock.unlock()
    }
  }
  private static let appFoldersLock = NSLock()
  // Guarded by `appFoldersLock`.
  nonisolated(unsafe) private static var appFoldersShown = true
  /// More app folders than anyone has; a hostile container list stops here.
  static let maxAppFolders = 500

  public static func isDrive(_ url: URL) -> Bool {
    url.isFileURL && url.standardizedFileURL.path == drive.standardizedFileURL.path
  }

  /// The container of an app's documents folder (`…/<container>/Documents`), nil otherwise.
  public static func container(ofAppFolder url: URL) -> URL? {
    let standardized = url.standardizedFileURL
    guard standardized.lastPathComponent == documentsName else { return nil }
    let container = standardized.deletingLastPathComponent()
    guard container.deletingLastPathComponent().path == mobileDocuments.standardizedFileURL.path,
      container.lastPathComponent != drive.lastPathComponent
    else { return nil }
    return container
  }

  /// "iCloud~com~example~Sketchbook" or "com~apple~Numbers" → "Sketchbook", "Numbers":
  /// the name when the system offers no localized one.
  public static func fallbackName(ofContainer name: String) -> String {
    let last = name.split(separator: "~").last.map(String.init) ?? name
    return last.isEmpty ? name : last
  }

  /// The app's name as iCloud Drive shows it (the container's localized name).
  public static func appName(ofContainer container: URL) -> String {
    let localized = (try? container.resourceValues(forKeys: [.localizedNameKey]))?.localizedName
    if let localized, !localized.isEmpty, localized != container.lastPathComponent {
      return localized
    }
    return fallbackName(ofContainer: container.lastPathComponent)
  }

  /// Every app's documents folder, as items named after the app. Blocking
  /// (iCloud may be slow): call from a background task.
  public static func appFolders(includeHidden: Bool, in root: URL = mobileDocuments) -> [FileItem] {
    let keys: [URLResourceKey] = [.isDirectoryKey]
    guard
      let containers = try? FileManager.default.contentsOfDirectory(
        at: root, includingPropertiesForKeys: keys, options: [])
    else {
      return []
    }
    var folders: [FileItem] = []
    for container in containers.prefix(maxAppFolders)
    where container.lastPathComponent != drive.lastPathComponent {
      let documents = container.appendingPathComponent(documentsName, isDirectory: true)
      let documentKeys: Set<URLResourceKey> = [
        .isDirectoryKey, .contentModificationDateKey, .creationDateKey, .isHiddenKey,
      ]
      guard let values = try? documents.resourceValues(forKeys: documentKeys),
        values.isDirectory == true
      else { continue }
      let name = appName(ofContainer: container)
      if !includeHidden && name.hasPrefix(".") { continue }
      folders.append(
        FileItem(
          url: documents, name: name, isDirectory: true, modified: values.contentModificationDate,
          created: values.creationDate, kindDescription: String(localized: "Folder")))
    }
    return folders
  }

  /// The path iCloud Drive shows for a folder: "iCloud Drive", then the app's name
  /// for an app's folder, then the folders below. Nil outside iCloud Drive.
  public static func segments(of url: URL, in root: URL = mobileDocuments)
    -> [(url: URL, title: String)]?
  {
    let path = url.standardizedFileURL.path
    let base = root.standardizedFileURL.path
    guard FSIdentity.path(path, isInside: base), path != base else { return nil }
    let parts = path.dropFirst(base.count).split(separator: "/").map(String.init)
    guard let containerName = parts.first else { return nil }
    let driveFolder = root.appendingPathComponent(Self.drive.lastPathComponent, isDirectory: true)
    var result = [(url: driveFolder, title: String(localized: "iCloud Drive"))]
    var current: URL
    var rest: ArraySlice<String>
    if containerName == driveFolder.lastPathComponent {
      current = driveFolder
      rest = parts.dropFirst()
    } else {
      // an app's private data: no iCloud Drive path
      guard parts.count >= 2, parts[1] == documentsName else { return nil }
      let container = root.appendingPathComponent(containerName, isDirectory: true)
      current = container.appendingPathComponent(documentsName, isDirectory: true)
      result.append((url: current, title: appName(ofContainer: container)))
      rest = parts.dropFirst(2)
    }
    for part in rest {
      current = current.appendingPathComponent(part, isDirectory: true)
      result.append((url: current, title: part))
    }
    return result
  }
}
