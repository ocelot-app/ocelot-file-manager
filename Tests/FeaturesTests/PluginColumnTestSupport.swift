import AppKit
import Foundation

/// One test plugin with a badge column "mark": marks the paths ending in
/// `suffix` with a badge of `color`.
struct BadgePlugin {
  let name: String
  let suffix: String
  let answer: BadgeAnswer

  init(_ name: String, suffix: String, color: String) {
    self.name = name
    self.suffix = suffix
    answer = BadgeAnswer(color: color)
  }

  /// The column as the catalog and the pane's values know it.
  var column: ColumnID { ColumnID("dev.test.\(name)/mark") }
  /// The column as the list's layout knows it.
  @MainActor var layoutID: String { PaneModel.pluginColumnPrefix + column.rawValue }

  fileprivate func write(into plugins: URL) throws {
    let folder = plugins.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try """
    { "id": "dev.test.\(name)", "name": "\(name)", "version": "0.1", "runtime": "javascript",
      "hostAPI": { "min": "0.9", "max": "1" }, "permissions": [], "commands": [],
      "entry": "main.js", "columns": [ { "id": "mark", "title": "Mark", "badge": true } ] }
    """.write(to: folder.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
    try "".write(to: folder.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)
  }
}

/// What a test plugin answers; a test changes it between two requests.
final class BadgeAnswer: @unchecked Sendable {
  private let lock = NSLock()
  // Guarded by `lock`.
  private var current: String

  init(color: String) { current = color }

  var color: String {
    get {
      lock.lock()
      defer { lock.unlock() }
      return current
    }
    set {
      lock.lock()
      current = newValue
      lock.unlock()
    }
  }
}

private struct BadgeRuntime: PluginRuntime {
  let suffix: String
  let answer: BadgeAnswer

  func activate() async throws {}
  func execute(_ command: CommandID, context: CommandContext) async throws {}
  func columnValues(_ column: ColumnID, paths: [String], context: CommandContext) async throws
    -> [String: ColumnValue]
  {
    let color = answer.color
    let marked = paths.filter { $0.hasSuffix(suffix) }
    return Dictionary(
      uniqueKeysWithValues: marked.map { ($0, .badge(symbol: "circle.fill", colorName: color)) })
  }
  func deactivate() async {}
}

extension PaneHarness {
  /// A catalog with the plugins found and enabled. A pane holds it weakly: the caller keeps it.
  func catalog(of badgePlugins: [BadgePlugin]) throws -> PluginCatalog {
    let folder = try dir("Plugins")
    for plugin in badgePlugins { try plugin.write(into: folder) }
    let catalog = PluginCatalog(
      pluginsDirectory: folder,
      services: HostServices(notify: { _ in }, openURL: { _ in }, log: { _, _, _ in }))
    catalog.runtimeFactory = { manifest, _, _ in
      let plugin = badgePlugins.first { manifest.id == "dev.test.\($0.name)" }
      return BadgeRuntime(
        suffix: plugin?.suffix ?? "", answer: plugin?.answer ?? BadgeAnswer(color: "gray"))
    }
    catalog.scan()
    for plugin in badgePlugins { catalog.setEnabled("dev.test.\(plugin.name)", true) }
    return catalog
  }
}

/// Looks into the list's table in a hosted window.
@MainActor
enum HostedTable {
  static func table(in window: NSWindow?) -> NSTableView? {
    window?.contentView.flatMap(find(in:))
  }

  /// The colour of the badge on the row's icon; nil: no badge.
  static func badgeTint(row: Int, in window: NSWindow?) -> NSColor? {
    guard let table = table(in: window), row < table.numberOfRows,
      let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView
    else { return nil }
    let badge = cell.subviews.compactMap { $0 as? NSImageView }
      .first { $0 !== cell.imageView && !$0.isHidden }
    return badge?.contentTintColor
  }

  private static func find(in view: NSView) -> NSTableView? {
    if let table = view as? NSTableView { return table }
    for subview in view.subviews {
      if let table = find(in: subview) { return table }
    }
    return nil
  }
}
