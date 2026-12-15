import AppIntents
import Foundation

/// Shortcuts actions, in every edition: open a
/// folder, reveal items, get the frontmost pane's selection. They run inside
/// Ocelot and act through the app's `AppActions`.
@MainActor
enum ShortcutsBridge {
  /// Set when the app starts; nil only before it finished starting.
  static var app: AppActions?
  /// A Shortcut may pass a long list; the rest is ignored.
  static let maxItems = 500

  static func require() throws -> AppActions {
    guard let app else { throw ShortcutsError.notReady }
    return app
  }

  /// Files on disk only, each once, capped.
  static func fileURLs(_ files: [IntentFile]) throws -> [URL] {
    var seen = Set<String>()
    let urls = files.compactMap(\.fileURL).filter(\.isFileURL).map(\.standardizedFileURL)
      .filter { seen.insert($0.path).inserted }
    guard !urls.isEmpty else { throw ShortcutsError.notOnDisk }
    return Array(urls.prefix(maxItems))
  }
}

enum ShortcutsError: Error, CustomLocalizedStringResourceConvertible {
  case notReady
  case notOnDisk

  var localizedStringResource: LocalizedStringResource {
    switch self {
    case .notReady: return "Ocelot is still starting. Try again in a moment."
    case .notOnDisk: return "Ocelot can only open files and folders on disk."
    }
  }
}

struct OpenFolderIntent: AppIntent {
  static let title: LocalizedStringResource = "Open Folder in Ocelot"
  static let description = IntentDescription("Opens a folder in a new Ocelot tab.")
  static let openAppWhenRun = true

  /// No content-type filter here: that needs macOS 15. A file passed in is
  /// shown selected in its folder, like "Open in Ocelot" does.
  @Parameter(title: "Folder")
  var folder: IntentFile

  @MainActor
  func perform() async throws -> some IntentResult {
    try ShortcutsBridge.require().open(try ShortcutsBridge.fileURLs([folder]))
    return .result()
  }
}

struct RevealItemsIntent: AppIntent {
  static let title: LocalizedStringResource = "Reveal in Ocelot"
  static let description = IntentDescription(
    "Shows files and folders selected in their folder in Ocelot.")
  static let openAppWhenRun = true

  @Parameter(title: "Items")
  var items: [IntentFile]

  @MainActor
  func perform() async throws -> some IntentResult {
    try ShortcutsBridge.require().reveal(try ShortcutsBridge.fileURLs(items))
    return .result()
  }
}

struct GetSelectionIntent: AppIntent {
  static let title: LocalizedStringResource = "Get Ocelot Selection"
  static let description = IntentDescription(
    "The items selected in Ocelot's frontmost pane, as files.")

  @MainActor
  func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
    let selected = try ShortcutsBridge.require().selection().prefix(ShortcutsBridge.maxItems)
    return .result(value: selected.map { IntentFile(fileURL: $0) })
  }
}
