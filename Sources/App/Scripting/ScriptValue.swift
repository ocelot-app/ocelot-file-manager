import AppKit

/// Values a script hands in and the coerced values it asks back for.
///
/// In: commands and settable properties declare their values as "any", so
/// AppKit passes them on as they came: a reference (`folder "Docs" of home`),
/// a file (`POSIX file "/tmp"`), an alias, a POSIX path as text, or a list of
/// those, either still as Apple Event descriptors or already evaluated into
/// wrappers. All of them become file URLs here, or a script error.
///
/// Out: `get … as alias`, `as alias list` and `as text` of items.
@MainActor
enum ScriptValue {
  static func fileURLs(_ value: Any?) throws -> [URL] {
    var urls: [URL] = []
    try collect(value, into: &urls)
    return urls
  }

  private static func collect(_ value: Any?, into urls: inout [URL]) throws {
    switch value {
    case nil: return
    case let item as ScriptableItem: try append(item.url, to: &urls)
    case let window as ScriptableWindow:
      guard let target = window.target else { throw notOnDisk }
      try append(target.url, to: &urls)
    case let list as [Any]:
      for element in list { try collect(element, into: &urls) }
    case let specifier as NSScriptObjectSpecifier:
      try collect(evaluate(specifier), into: &urls)
    case let descriptor as NSAppleEventDescriptor:
      try collect(descriptor, into: &urls)
    case let url as URL:
      guard url.isFileURL else { throw notOnDisk }
      try append(url.standardizedFileURL, to: &urls)
    case let text as String:
      try append(try url(fromPath: text), to: &urls)
    default:
      throw notOnDisk
    }
  }

  private static func append(_ url: URL, to urls: inout [URL]) throws {
    guard urls.count < ScriptingContext.maxItems else {
      throw ScriptingContext.Failure.badInput(
        String(localized: "At most \(ScriptingContext.maxItems) items at a time."))
    }
    urls.append(url)
  }

  private static func collect(_ descriptor: NSAppleEventDescriptor, into urls: inout [URL]) throws {
    switch descriptor.descriptorType {
    case typeAEList:
      // Descriptor lists count from 1.
      guard descriptor.numberOfItems > 0 else { return }
      for index in 1...descriptor.numberOfItems {
        if let element = descriptor.atIndex(index) { try collect(element, into: &urls) }
      }
    case typeObjectSpecifier:
      guard let specifier = NSScriptObjectSpecifier(descriptor: descriptor) else { throw notOnDisk }
      try collect(evaluate(specifier), into: &urls)
    case typeFileURL, typeAlias, typeBookmarkData:
      guard let url = descriptor.fileURLValue, url.isFileURL else { throw notOnDisk }
      try append(url.standardizedFileURL, to: &urls)
    case typeUnicodeText, typeUTF8Text, typeText:
      try append(try url(fromPath: descriptor.stringValue ?? ""), to: &urls)
    default:
      throw notOnDisk
    }
  }

  /// A reference from the application down; what it names must exist.
  private static func evaluate(_ specifier: NSScriptObjectSpecifier) throws -> Any {
    guard let value = specifier.objectsByEvaluatingSpecifier else {
      throw ScriptingContext.Failure.noSuchObject
    }
    return value
  }

  /// A POSIX path as text: absolute, or starting at Home with "~".
  private static func url(fromPath text: String) throws -> URL {
    let expanded = (text as NSString).expandingTildeInPath
    guard expanded.hasPrefix("/"), !expanded.contains("\0"),
      expanded.utf8.count <= AutomationLimits.maxPathBytes
    else {
      throw ScriptingContext.Failure.badInput(
        String(localized: "A path as text must be a POSIX path, such as \"/Users/me/Documents\"."))
    }
    return URL(fileURLWithPath: expanded).standardizedFileURL
  }

  private static var notOnDisk: ScriptingContext.Failure {
    .badInput(String(localized: "Only files and folders on disk can be used here."))
  }

  // MARK: Coercions

  static let aliasList = FourCharCode(code: "alst")

  /// The answer to `get … as <type>` for items, or nil when the type is not
  /// one of these (AppKit answers then).
  static func coerced(_ items: [ScriptableItem], to type: FourCharCode, single: Bool)
    -> NSAppleEventDescriptor?
  {
    switch type {
    case typeAlias, typeFileURL:
      // A file URL; AppleScript makes the alias from it.
      return single ? items.first.map(fileDescriptor) : list(items.map(fileDescriptor))
    case aliasList:
      return list(items.map(fileDescriptor))
    case typeUnicodeText, typeText, typeUTF8Text:
      let paths = items.map {
        NSAppleEventDescriptor(
          string: HFSPath.string(
            for: $0.url, isFolder: $0.isFolder, startupDiskName: ScriptFileSystem.startupDiskName))
      }
      return single ? paths.first : list(paths)
    default:
      return nil
    }
  }

  private static func fileDescriptor(_ item: ScriptableItem) -> NSAppleEventDescriptor {
    NSAppleEventDescriptor(fileURL: URL(fileURLWithPath: item.url.path, isDirectory: item.isFolder))
  }

  private static func list(_ elements: [NSAppleEventDescriptor]) -> NSAppleEventDescriptor {
    let list = NSAppleEventDescriptor.list()
    for (offset, element) in elements.enumerated() {
      list.insert(element, at: offset + 1)  // descriptor lists count from 1
    }
    return list
  }
}
