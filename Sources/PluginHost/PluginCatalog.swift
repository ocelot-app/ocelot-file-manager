import Foundation
import Observation

/// Discovery, validation, enable/disable, dispatch with watchdog (PLUGINS.md §3, §4, §7).
@MainActor
@Observable
public final class PluginCatalog {
  public static let commandTimeout: TimeInterval = 10
  public static let columnTimeout: TimeInterval = 2
  /// A manifest is a few KB; anything larger is not a manifest.
  public static let maxManifestBytes = 1_024 * 1_024
  /// Paths per batched column call; beyond this the column shows "…".
  nonisolated public static let columnBatchCap = 2_000
  /// Tests shorten the deadlines; nil → the constants above.
  public static var commandTimeoutOverride: TimeInterval?
  public static var columnTimeoutOverride: TimeInterval?
  static var effectiveTimeout: TimeInterval { commandTimeoutOverride ?? commandTimeout }
  static var effectiveColumnTimeout: TimeInterval { columnTimeoutOverride ?? columnTimeout }

  public let columnCache = ColumnCache()
  /// The folders of files plugin columns name in `refreshWhenChanged`.
  let refreshWatchers = ColumnRefreshWatchers()
  /// Tests inject a fake runtime; production builds JSPluginRuntime / ProcessPluginRuntime.
  public var runtimeFactory: ((PluginManifest, URL, HostServices) -> any PluginRuntime)?
  /// Where the runtimes this catalog builds give plugins their temporary
  /// folders; tests move it into their sandbox so workers leave nothing behind.
  public var temporaryRoot = PluginSeatbelt.defaultTemporaryRoot

  public private(set) var plugins: [PluginRecord] = []
  /// What the last scan could not load (folders skipped, a damaged consent
  /// file), newest last. A skipped folder has no record whose log could say
  /// why, so Settings ▸ Plugins shows these lines on their own.
  public private(set) var catalogLog: [String] = []
  public let pluginsDirectory: URL
  /// Fired after every (re)scan and enable/disable so the host can re-register commands.
  public var onChange: (() -> Void)?
  /// In-app toast for auto-disable notices.
  public var onNotice: ((String) -> Void)?
  /// A plugin invalidated some of its column values: panes re-ask for the rows on screen.
  public var onColumnValuesChanged: (() -> Void)?

  let services: HostServices
  private var watcher: DirectoryWatcher?
  private var rescanTask: Task<Void, Never>?
  /// `[plugin id: consent]` — enabling is consent to that exact permission
  /// set and those files. Kept in a signed file no plugin may write
  /// (PluginConsentStore), never in UserDefaults: a sandboxed child still
  /// reaches the preferences daemon.
  let consents: PluginConsentStore
  let consentKeySource: ConsentKeySource
  /// The key that signs the consents, read once (`loadConsentKey`): nil when
  /// there is none yet or it could not be read.
  var consentKey: Data?
  var consentKeyLoaded = false
  /// A plugin staged by Install Plugin… and waiting for the user's answer.
  var pendingInstall: PendingInstall?
  /// `.ocelotplugin` packages opened from Finder, waiting for Settings ▸ Plugins.
  public internal(set) var installRequests: [URL] = []

  /// Without a `consentKey` nothing can be signed, so every plugin stays off.
  public init(
    pluginsDirectory: URL? = nil, services: HostServices,
    consentKey: ConsentKeySource = .unavailable
  ) {
    self.pluginsDirectory = pluginsDirectory ?? Self.defaultDirectory
    self.services = services
    self.consentKeySource = consentKey
    self.consents = PluginConsentStore(pluginsDirectory: self.pluginsDirectory)
    refreshWatchers.onStale = { [weak self] columns in
      Task { @MainActor in await self?.columnsWentStale(columns) }
    }
  }

  /// Where the consents live (tests check that no plugin folder can reach it).
  public var consentFileURL: URL { consents.fileURL }

  nonisolated public static var defaultDirectory: URL {
    PersistenceService.dataFolderURL.appendingPathComponent("Plugins", isDirectory: true)
  }

  // MARK: Discovery

  /// Scans the Plugins folder (created when missing). Junk entries are skipped
  /// but logged. Plugin scripts are NOT evaluated here — activation is lazy.
  public func scan() {
    catalogLog = []
    let consents = loadConsents()
    // Keyed by folder, which is unique even when two folders claim the same id.
    let previousByFolder = Dictionary(
      plugins.map { ($0.folderURL.path, $0) }, uniquingKeysWith: { first, _ in first })
    var found: [PluginRecord] = []
    var seenIDs = Set<String>()
    for folder in pluginFolders() {
      guard let manifest = loadManifest(in: folder) else { continue }
      var status: PluginRecord.Status = .ok
      if let reason = Self.validate(manifest, folder: folder, seen: seenIDs) {
        status = .incompatible(reason)
      }
      seenIDs.insert(Self.idKey(manifest.id))
      let consent = consents[manifest.id]
      let consented = consent?.permissions == manifest.permissionFingerprint
      let record = PluginRecord(
        folderURL: folder, manifest: manifest, status: status,
        isEnabled: status == .ok && consented)
      // Checked against the files before the plugin runs (`checkContent`).
      if consented { record.consentedContent = consent?.content }
      if let old = previousByFolder[folder.path] {
        for line in old.log { record.append(log: line) }
      }
      if status == .ok, !consented, consent != nil {
        record.reconsent = .permissionsChanged
        record.append(log: "permissions changed since it was enabled — enable it again to consent")
      }
      found.append(record)
    }
    plugins = found
    onChange?()
    checkContentInBackground()
  }

  private func pluginFolders() -> [URL] {
    do {
      try FileManager.default.createDirectory(
        at: pluginsDirectory, withIntermediateDirectories: true)
      let entries = try FileManager.default.contentsOfDirectory(
        at: pluginsDirectory, includingPropertiesForKeys: [.isDirectoryKey],
        options: [.skipsHiddenFiles])
      var folders: [URL] = []
      for entry in entries {
        if (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
          folders.append(entry)
        } else {
          // A link to a plugin folder is not followed: the folder must be in Plugins.
          logCatalog("warning", "skipped \(entry.lastPathComponent): not a plugin folder")
        }
      }
      return folders.sorted { $0.lastPathComponent < $1.lastPathComponent }
    } catch {
      logCatalog("error", "cannot read the Plugins folder: \(error.localizedDescription)")
      return []
    }
  }

  private func loadManifest(in folder: URL) -> PluginManifest? {
    do {
      return try Self.readManifest(in: folder)
    } catch {
      let reason = (error as? ManifestProblem)?.reason ?? "\(error)"
      logCatalog("warning", "skipped \(folder.lastPathComponent): \(reason)")
      return nil
    }
  }

  /// Why a folder's manifest cannot be read, in the log's words.
  struct ManifestProblem: Error {
    let reason: String
  }

  static func readManifest(in folder: URL) throws -> PluginManifest {
    let manifestURL = folder.appendingPathComponent("manifest.json")
    // A regular file, not a link elsewhere nor a FIFO: the scan runs at launch and must end.
    guard
      let values = try? manifestURL.resourceValues(forKeys: [
        .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey,
      ]),
      values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize
    else {
      throw ManifestProblem(reason: "no manifest.json (or not a regular file)")
    }
    guard size <= Self.maxManifestBytes else {
      throw ManifestProblem(reason: "manifest.json is larger than \(Self.maxManifestBytes) bytes")
    }
    do {
      return try PluginManifest.decode(try Data(contentsOf: manifestURL))
    } catch {
      throw ManifestProblem(reason: "malformed manifest (\(error))")
    }
  }

  /// Ids are joined into qualified ids and folder names: letters, digits,
  /// `.`, `_`, `-`, up to 128, not starting with a dot. A `/` would let
  /// `a` + `b/c` collide with `a/b` + `c`.
  nonisolated public static let maxIDLength = 128

  nonisolated public static func isValidID(_ id: String) -> Bool {
    guard let first = id.unicodeScalars.first, first != ".", id.unicodeScalars.count <= maxIDLength
    else { return false }
    return id.unicodeScalars.allSatisfy { scalar in
      ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || ("0"..."9").contains(scalar)
        || scalar == "." || scalar == "_" || scalar == "-"
    }
  }

  /// Plugin ids name the plugin's data and temporary folders, and the
  /// default Mac volume does not tell case apart: `com.a.x` and `COM.A.X`
  /// would share one data folder, so they count as one id. Ids are ASCII
  /// (`isValidID`), where lowercasing is exact case folding.
  static func idKey(_ id: String) -> String { id.lowercased() }

  private static func firstRepeated(_ ids: [String]) -> String? {
    var seen: Set<String> = []
    return ids.first { !seen.insert($0).inserted }
  }

  /// Nil when the manifest can be loaded; otherwise the human-readable reason.
  /// `seen` holds the `idKey` of every id loaded before this one.
  public static func validate(_ manifest: PluginManifest, folder: URL?, seen: Set<String>)
    -> String?
  {
    if let reason = idProblem(manifest, seen: seen) { return reason }
    if let reason = refreshTriggerProblem(manifest) { return reason }
    if let reason = ManifestLimits.violation(in: manifest) { return reason }
    if !manifest.unknownPermissions.isEmpty {
      return "unknown permissions: \(manifest.unknownPermissions.joined(separator: ", "))"
    }
    if !HostAPIVersion.range(manifest.hostAPI, contains: .current) {
      return
        "needs host API \(manifest.hostAPI.min)…\(manifest.hostAPI.max), this host is \(HostAPIVersion.current)"
    }
    if !manifest.hasPlainEntryName { return "entry must be a file name inside the plugin folder" }
    if manifest.runtime == .process,
      (manifest.parsedPermissions ?? []).contains(where: {
        if case .appOpen = $0 { return true }
        return false
      })
    {
      return "app.open is for JavaScript plugins; process plugins have no openInApp call"
    }
    if let folder { return entryProblem(folder.appendingPathComponent(manifest.entry), manifest) }
    return nil
  }

  /// The plugin's id, and its command and column ids: well-formed and unique.
  private static func idProblem(_ manifest: PluginManifest, seen: Set<String>) -> String? {
    if manifest.id.isEmpty { return "empty id" }
    if !isValidID(manifest.id) {
      return "id \(manifest.id): letters, digits, '.', '_' and '-' only, up to \(maxIDLength)"
    }
    if seen.contains(idKey(manifest.id)) { return "duplicate id \(manifest.id)" }
    if let bad = manifest.commands.map(\.id.rawValue).first(where: { !isValidID($0) }) {
      return "command id \(bad): letters, digits, '.', '_' and '-' only"
    }
    if let bad = manifest.columns.map(\.id.rawValue).first(where: { !isValidID($0) }) {
      return "column id \(bad): letters, digits, '.', '_' and '-' only"
    }
    // Ids must be unique within the manifest: a column listed twice would be
    // laid out twice, and the table cannot place a column past its last slot.
    if let twice = firstRepeated(manifest.commands.map(\.id.rawValue)) {
      return "duplicate command id \(twice)"
    }
    if let twice = firstRepeated(manifest.columns.map(\.id.rawValue)) {
      return "duplicate column id \(twice)"
    }
    return nil
  }

  private static func refreshTriggerProblem(_ manifest: PluginManifest) -> String? {
    for column in manifest.columns {
      if column.refreshWhenChanged.count > RefreshTrigger.maxPerColumn {
        return
          "column \(column.id.rawValue): at most \(RefreshTrigger.maxPerColumn) refreshWhenChanged entries"
      }
      if let bad = column.refreshWhenChanged.first(where: { !RefreshTrigger.isValid($0) }) {
        return
          "column \(column.id.rawValue): refreshWhenChanged \(bad) must be a relative path without '..'"
      }
    }
    return nil
  }

  /// The entry is a regular file in the plugin folder, not a link that leads
  /// out of it or a FIFO that blocks the reader; a script is small enough to
  /// read whole.
  private static func entryProblem(_ entry: URL, _ manifest: PluginManifest) -> String? {
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
    guard let values = try? entry.resourceValues(forKeys: keys) else {
      return "entry file \(manifest.entry) is missing"
    }
    guard values.isRegularFile == true, values.isSymbolicLink != true else {
      return "entry \(manifest.entry) must be a regular file, not a link"
    }
    if manifest.runtime == .process {
      guard FileManager.default.isExecutableFile(atPath: entry.path) else {
        return "entry \(manifest.entry) is not executable (chmod +x)"
      }
    } else if (values.fileSize ?? 0) > JSPluginRuntime.maxEntryBytes {
      return "entry \(manifest.entry) is larger than \(JSPluginRuntime.maxEntryBytes) bytes"
    }
    return nil
  }

  /// DEBUG hot reload: watch the Plugins folder, rescan on change (debounced).
  public func startWatching() {
    watcher = DirectoryWatcher(url: pluginsDirectory) { [weak self] _ in
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.rescanTask?.cancel()
        self.rescanTask = Task { [weak self] in
          try? await Task.sleep(for: .milliseconds(400))
          guard !Task.isCancelled else { return }
          self?.reloadAll()
        }
      }
    }
  }

  /// Tears every runtime down and rescans (Settings ▸ Reload All, hot reload).
  public func reloadAll() {
    for plugin in plugins {
      plugin.reset(enabled: plugin.isEnabled)
      dropColumns(of: plugin)
    }
    scan()
  }

  // MARK: Enable / disable

  /// Turning a plugin on is consent to its permissions and to its files as
  /// they are now: they are hashed off the main actor and the consent is
  /// recorded then (`consentTask`); a call made meanwhile waits for it.
  public func setEnabled(_ id: String, _ enabled: Bool) {
    guard let plugin = plugins.first(where: { $0.id == id }) else { return }
    if case .incompatible = plugin.status, enabled { return }
    plugin.reset(enabled: enabled)
    plugin.reconsent = nil
    plugin.consentedContent = nil
    plugin.consentTask?.cancel()
    if enabled {
      plugin.consentTask = Task { [weak self] in await self?.recordConsent(for: plugin) }
    } else {
      plugin.consentTask = nil
      dropColumns(of: plugin)  // columns AND cached values go immediately
      storeConsent(nil, for: id)
    }
    onChange?()
  }

  /// App quit: polite shutdown for every live runtime (stragglers are terminated after 1 s).
  public func shutdownAll() {
    for plugin in plugins { plugin.shutDownRuntime() }
    refreshWatchers.stopAll()
  }

  /// A line about the catalog itself: kept for Settings and passed to the host's log.
  func logCatalog(_ level: String, _ message: String) {
    let line = "[\(level)] \(message)"
    // A damaged consent file is reported by every load, not only the scan's.
    guard !catalogLog.contains(line) else { return }
    catalogLog.append(line)
    if catalogLog.count > PluginRecord.maxLogLines {
      catalogLog.removeFirst(catalogLog.count - PluginRecord.maxLogLines)
    }
    services.log("catalog", level, message)
  }

  public func append(log line: String, to pluginID: String) {
    plugins.first { $0.id == pluginID }?.append(log: line)
  }
}
