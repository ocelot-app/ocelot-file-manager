import Foundation
import Observation

/// Contributions qualified by owner, and the batched, cached column values.
extension PluginCatalog {
  // MARK: Contributions

  /// Every contribution is known by its owner: `plugin:<plugin id>/<id>`. Two
  /// plugins may use the same command or column id, and each menu item, column
  /// and cache entry still reaches exactly the plugin that declared it.
  nonisolated public static let qualifiedPrefix = "plugin:"

  nonisolated public static func qualifiedCommandID(plugin: String, command: CommandID) -> CommandID
  {
    CommandID("\(qualifiedPrefix)\(plugin)/\(command.rawValue)")
  }

  /// `<plugin id>/<column id>`, without `qualifiedPrefix`: the catalog and its
  /// cache key columns by this; the list adds the prefix to tell them from
  /// built-in columns (`PaneModel.pluginColumnPrefix`).
  nonisolated public static func qualifiedColumnID(plugin: String, column: ColumnID) -> ColumnID {
    ColumnID("\(plugin)/\(column.rawValue)")
  }

  public struct PluginCommand {
    public let plugin: PluginRecord
    /// As declared in the manifest (the id the plugin's handler knows).
    public let declared: CommandDescriptor
    public var qualifiedID: CommandID {
      PluginCatalog.qualifiedCommandID(plugin: plugin.id, command: declared.id)
    }
    /// Under its qualified id: what the host registers and menus render.
    public var descriptor: CommandDescriptor {
      var copy = declared
      copy.id = qualifiedID
      return copy
    }
  }

  public struct PluginColumn {
    public let plugin: PluginRecord
    /// As declared in the manifest (the id the plugin's provider knows).
    public let declared: ColumnSpec
    public var qualifiedID: ColumnID {
      PluginCatalog.qualifiedColumnID(plugin: plugin.id, column: declared.id)
    }
    /// The spec under its qualified id (what the list shows).
    public var spec: ColumnSpec {
      var copy = declared
      copy.id = qualifiedID
      return copy
    }
  }

  /// Commands contributed by plugins that may run right now.
  public var activeCommands: [PluginCommand] {
    plugins.filter(\.canRun).flatMap { plugin in
      plugin.manifest.commands.map { PluginCommand(plugin: plugin, declared: $0) }
    }
  }

  /// Columns contributed by plugins that may run right now.
  public var activeColumns: [PluginColumn] {
    plugins.filter(\.canRun).flatMap { plugin in
      plugin.manifest.columns.map { PluginColumn(plugin: plugin, declared: $0) }
    }
  }

  // MARK: Columns (PLUGINS.md §6)

  public struct ColumnItem: Sendable, Hashable {
    public let path: String
    public let mtime: Date?
    public init(path: String, mtime: Date?) {
      self.path = path
      self.mtime = mtime
    }
  }

  /// Values for one column over one listing: cache first, then ONE batched call for
  /// the missing paths (`columnTimeout` budget; over budget → strike + empty cells).
  /// Beyond `columnBatchCap` paths the extra items show "…". Returns path → value.
  public func columnValues(_ entry: PluginColumn, items: [ColumnItem], context: CommandContext)
    async -> [String: ColumnValue]
  {
    let plugin = entry.plugin
    let column = entry.declared
    guard plugin.canRun else { return [:] }
    let directory = context.directoryPath
    refreshWatchers.watch(entry.qualifiedID, triggers: column.refreshWhenChanged, from: directory)
    var result: [String: ColumnValue] = [:]
    var keyed = await takeCached(items, of: entry, into: &result)
    if keyed.isEmpty { return result }
    if keyed.count > Self.columnBatchCap {
      for entry in keyed[Self.columnBatchCap...] { result[entry.item.path] = .text("…") }
      keyed = Array(keyed.prefix(Self.columnBatchCap))
    }
    let paths = keyed.map(\.item.path)
    let columnID = column.id
    guard
      let fetched = await dispatch(
        to: plugin, base: Self.effectiveColumnTimeout, what: "column \(columnID.rawValue)",
        { try await $0.columnValues(columnID, paths: paths, context: context) })
    else { return result }
    await keep(fetched, for: keyed, of: entry, directory: directory, into: &result)
    return result
  }

  /// Puts the cached values into `result`; returns the items still missing,
  /// each with its cache key.
  private func takeCached(
    _ items: [ColumnItem], of entry: PluginColumn, into result: inout [String: ColumnValue]
  ) async -> [(item: ColumnItem, key: String)] {
    let keyed = items.map { item in
      (
        item: item,
        key: ColumnCache.key(path: item.path, mtime: item.mtime, column: entry.qualifiedID)
      )
    }
    let hits = await columnCache.lookup(keyed.map(\.key))
    var missing: [(item: ColumnItem, key: String)] = []
    for pair in keyed {
      if let hit = hits[pair.key] {
        result[pair.item.path] = hit
      } else {
        missing.append(pair)
      }
    }
    return missing
  }

  /// The plugin's answer, typed, into `result` and the cache. Never trust the
  /// declared type: a value of another type is an empty cell (and logged).
  private func keep(
    _ fetched: [String: ColumnValue], for keyed: [(item: ColumnItem, key: String)],
    of entry: PluginColumn, directory: String, into result: inout [String: ColumnValue]
  ) async {
    let column = entry.declared
    var stored:
      [(key: String, path: String, directory: String, column: ColumnID, value: ColumnValue)] =
        []
    var refused = 0
    for pair in keyed {
      let raw = fetched[pair.item.path] ?? .empty
      let value: ColumnValue
      if let typed = raw.typed(as: column.type) {
        value = typed
      } else {
        value = .empty
        refused += 1
      }
      result[pair.item.path] = value
      stored.append((pair.key, pair.item.path, directory, entry.qualifiedID, value))
    }
    await columnCache.store(stored)
    if refused > 0 {
      append(
        log:
          "column \(column.id.rawValue): \(refused) value(s) are not of type \(column.type.rawValue); shown empty",
        to: entry.plugin.id)
    }
  }

  /// Watcher event for a directory: drop exactly its cached entries.
  public func invalidateColumns(directory: String) async {
    await columnCache.invalidate(directory: directory)
  }

  /// A plugin says its values for one of its columns changed although the
  /// files did not (`git add`): drop exactly those entries and let the panes
  /// re-ask. Only the plugin's own column, at most `invalidationsPerSecond`.
  func pluginInvalidatedColumn(_ pluginID: String, column: String, paths: [String]?) async {
    guard let plugin = plugins.first(where: { $0.id == pluginID }), plugin.canRun else { return }
    guard plugin.manifest.columns.contains(where: { $0.id.rawValue == column }) else {
      plugin.append(log: "invalidateColumn ignored: \(column) is not a column of this plugin")
      return
    }
    guard plugin.outputLimiter.admitInvalidation() else {
      plugin.append(
        log:
          "invalidateColumn dropped: more than \(PluginOutputLimiter.invalidationsPerSecond) a second"
      )
      return
    }
    let qualified = Self.qualifiedColumnID(plugin: pluginID, column: ColumnID(column))
    if let paths, paths.count <= Self.columnBatchCap {
      await columnCache.invalidate(column: qualified, paths: paths)
    } else {
      await columnCache.invalidate(column: qualified)
    }
    onColumnValuesChanged?()
  }

  func dropColumns(of plugin: PluginRecord) {
    let columns = plugin.manifest.columns.map {
      Self.qualifiedColumnID(plugin: plugin.id, column: $0.id)
    }
    refreshWatchers.forget(Set(columns))
    Task { for column in columns { await columnCache.invalidate(column: column) } }
  }

  /// A file named in `refreshWhenChanged` changed: those columns' values are
  /// dropped and the panes re-ask. Host-side — the plugin is not involved.
  func columnsWentStale(_ columns: Set<ColumnID>) async {
    for column in columns { await columnCache.invalidate(column: column) }
    onColumnValuesChanged?()
  }
}
