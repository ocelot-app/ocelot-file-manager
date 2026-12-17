import Foundation
import JavaScriptCore

/// The `ocelot` global inside a plugin's JSContext. EVERY method checks the
/// manifest grant first and throws into JS otherwise, with no exceptions.
/// Lives on the plugin's serial queue; never hands JSValues out.
@objc protocol OcelotJSExports: JSExport {
  @objc(onCommand::) func onCommand(_ id: String, _ handler: JSValue)
  @objc(provideColumn::) func provideColumn(_ id: String, _ provider: JSValue)
  @objc(notify:::) func notify(_ title: String, _ body: String, _ level: JSValue)
  @objc(openURL:) func openURL(_ string: String)
  @objc(openInApp::) func openInApp(_ bundleID: String, _ path: String) -> Bool
  @objc(spawn:::) func spawn(_ tool: String, _ args: JSValue, _ cwd: JSValue) -> [String: Any]
  @objc(readText:) func readText(_ path: String) -> String
  @objc(log::) func log(_ level: String, _ message: String)
  @objc(invalidateColumn::) func invalidateColumn(_ id: String, _ paths: JSValue)
  @objc(storageGet:) func storageGet(_ key: String) -> String?
  @objc(storageSet::) func storageSet(_ key: String, _ value: String)
  @objc(storageRemove:) func storageRemove(_ key: String)
  @objc(storageKeys) func storageKeys() -> [String]
}

/// Where a tier-A plugin's tools run: its writable roots and the launcher.
struct ToolSandbox {
  var dataRoot: URL
  var temporaryRoot: URL
  var launcherPath: String
  var homeFolder = FileManager.default.homeDirectoryForCurrentUser
}

final class HostBridge: NSObject, OcelotJSExports {
  let pluginID: String
  /// The manifest's name: every notice carries it, whatever the plugin writes.
  let pluginName: String
  let grants: Set<Permission>
  let services: HostServices
  let toolSandbox: ToolSandbox
  /// The columns this plugin declared: the only ones it may invalidate.
  let columnIDs: Set<String>
  /// `storage.json` in the plugin's data folder; nil until first use.
  private var storage: PluginStorage?
  /// Set by the runtime right before a handler runs (same queue).
  var currentContext: CommandContext?
  /// What the plugin is being asked right now. Column providers are lookups
  /// (PLUGINS.md §6): they run on every directory load without a user action,
  /// so nothing visible may come out of them. The script's top level
  /// (`activation`) runs lazily, often inside a column call: it registers
  /// handlers and nothing else.
  enum CallKind { case command, column, activation }
  private(set) var currentCall: CallKind?
  /// How long a tool spawned by the current call may run.
  private var toolTimeout = SandboxedTool.timeout
  /// Links and apps opened by the running command; one is "open here", more is a loop.
  private var opensThisCall = 0
  static let maxOpensPerCommand = 1
  /// JSValues retain the context, and the context retains this bridge (it is the
  /// `ocelot` global). `releaseHandlers()` breaks that cycle on deactivation.
  private(set) var handlers: [String: JSValue] = [:]
  private(set) var columnProviders: [String: JSValue] = [:]
  var onViolation: ((String) -> Void)?
  weak var context: JSContext?

  /// `readText` reads files up to the size a spawned tool may print (1 MB).
  static let maxReadTextBytes = SandboxedTool.maxOutput
  /// A link, not a payload: a plugin without the network must not carry a
  /// file out of the machine as query parameters of a URL it "opens".
  static let maxURLLength = 2_048

  init(
    pluginID: String, pluginName: String, grants: Set<Permission>, services: HostServices,
    toolSandbox: ToolSandbox, columnIDs: Set<String> = []
  ) {
    self.pluginID = pluginID
    self.pluginName = pluginName
    self.grants = grants
    self.services = services
    self.toolSandbox = toolSandbox
    self.columnIDs = columnIDs
  }

  func releaseHandlers() {
    handlers.removeAll()
    columnProviders.removeAll()
  }

  /// `toolTimeout` caps a tool this call spawns: a column call passes a share
  /// of its own budget, which is shorter than the tool's limit.
  func beginCall(
    _ kind: CallKind, context: CommandContext, toolTimeout: TimeInterval = SandboxedTool.timeout
  ) {
    currentCall = kind
    currentContext = context
    self.toolTimeout = min(toolTimeout, SandboxedTool.timeout)
    opensThisCall = 0
  }

  /// The top-level script: no context, no side effects.
  func beginActivation() {
    currentCall = .activation
    currentContext = nil
    opensThisCall = 0
  }

  func endCall() {
    currentCall = nil
    currentContext = nil
  }

  // MARK: JS surface

  func onCommand(_ id: String, _ handler: JSValue) {
    handlers[id] = handler
  }

  func provideColumn(_ id: String, _ provider: JSValue) {
    columnProviders[id] = provider
  }

  /// `level` is optional in JS: "warning", or information.
  func notify(_ title: String, _ body: String, _ level: JSValue) {
    guard sideEffectAllowed("notify") else { return }
    let level = NoticeLevel(pluginText: level.isString ? level.toString() : nil)
    services.notify(PluginNotice(plugin: pluginName, title: title, body: body, level: level))
  }

  func openURL(_ string: String) {
    guard require(.openURL), sideEffectAllowed("openURL") else { return }
    guard string.count <= Self.maxURLLength else {
      refuse("openURL: URLs longer than \(Self.maxURLLength) characters are refused")
      return
    }
    guard let url = URL(string: string), let scheme = url.scheme?.lowercased(),
      ["http", "https", "mailto"].contains(scheme)
    else {
      throwJS("openURL: only http(s) and mailto URLs are allowed")
      return
    }
    guard takeOpenBudget("openURL") else { return }
    services.openURL(url)
  }

  /// `app.open:<bundle id>`: the current folder or a selected folder opens in
  /// that app. Folders only — a file handed to Terminal would be run, to an
  /// editor it would be opened; both are more than "open here".
  func openInApp(_ bundleID: String, _ path: String) -> Bool {
    guard require(.appOpen(bundleID: bundleID)), sideEffectAllowed("openInApp") else {
      return false
    }
    guard let folder = allowedWorkingDirectory(path) else {
      refuse("openInApp: path must be the current folder or a selected item")
      return false
    }
    guard Self.isPlainDirectory(folder) else {
      throwJS("openInApp: only folders can be opened this way")
      return false
    }
    guard takeOpenBudget("openInApp") else { return false }
    return services.openInApp(bundleID, URL(fileURLWithPath: folder, isDirectory: true))
  }

  /// `cwd` may only be the context directory (the default) or a selected path;
  /// a plugin cannot run a tool in an arbitrary folder (PLUGINS.md §4). The
  /// tool runs under the plugin's Seatbelt profile; there is no unconfined path.
  func spawn(_ tool: String, _ args: JSValue, _ cwd: JSValue) -> [String: Any] {
    guard require(.processSpawn(tool: tool)) else {
      return SandboxedTool.Result.failure("permission denied").jsObject
    }
    // A tool runs for a command or a column, in its folder; the top-level
    // script has neither.
    guard currentContext != nil else {
      refuse("spawn: only from a command or a column provider")
      return SandboxedTool.Result.failure("no current folder").jsObject
    }
    guard let executable = SandboxedTool.resolve(tool) else {
      return SandboxedTool.Result.failure(
        "\(tool) was not found in \(SandboxedTool.searchDirectories.joined(separator: ", "))"
      ).jsObject
    }
    let arguments: [String]
    if args.isUndefined || args.isNull {
      arguments = []
    } else if let strings = ShallowJSValue.strings(args) {
      arguments = strings
    } else {
      refuse("spawn: args must be an array of at most \(ShallowJSValue.maxArguments) strings")
      return SandboxedTool.Result.failure("args must be an array of strings").jsObject
    }
    let workingDirectory: String?
    if cwd.isUndefined || cwd.isNull {
      workingDirectory = currentContext?.directoryPath
    } else {
      let requested = cwd.toString() ?? ""
      guard let allowed = allowedWorkingDirectory(requested) else {
        refuse("spawn: cwd must be the current folder or a selected path")
        return SandboxedTool.Result.failure("cwd is not part of the current context").jsObject
      }
      workingDirectory = allowed
    }
    let seatbelt: PluginSeatbelt
    do {
      seatbelt = try makeSeatbelt()
    } catch {
      return SandboxedTool.Result.failure("sandbox: \(error)").jsObject
    }
    return SandboxedTool.run(
      executable, arguments: arguments, cwd: workingDirectory, seatbelt: seatbelt,
      launcherPath: toolSandbox.launcherPath, timeout: toolTimeout
    ).jsObject
  }

  /// The share of a column call's budget a tool may use; the rest converts its
  /// output. Without it a slow `git status` inside a column provider would
  /// overrun the call and mark the whole plugin unresponsive.
  static let columnSpawnShare = 0.75

  private func allowedWorkingDirectory(_ requested: String) -> String? {
    guard let context = currentContext else { return nil }
    if requested == context.directoryPath || context.selectionPaths.contains(requested) {
      return requested
    }
    return nil
  }

  func readText(_ path: String) -> String {
    guard require(.fileReadText) else { return "" }
    let allowed = Set(currentContext?.selectionPaths ?? [])
    guard allowed.contains(path) else {
      throwJS("readText: path is not part of the current selection")
      return ""
    }
    // Size first: a selected 20 GB file must not be read into memory to be rejected.
    // Regular files only: a FIFO or device would block or never end.
    guard
      let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [
        .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey,
      ]),
      values.isRegularFile == true, values.isSymbolicLink != true,
      let size = values.fileSize, size <= Self.maxReadTextBytes
    else {
      throwJS("readText: file is missing, not a regular file, or larger than 1 MB")
      return ""
    }
    guard let data = FileManager.default.contents(atPath: path),
      let text = String(data: data, encoding: .utf8)
    else {
      throwJS("readText: file is unreadable or not UTF-8")
      return ""
    }
    return text
  }

  func log(_ level: String, _ message: String) {
    services.log(pluginID, level, message)
  }

  /// The plugin's values for one of its columns changed for `paths` (every
  /// path when undefined). Never from a column provider — that would be a
  /// loop (invalidate → fetch → invalidate …).
  func invalidateColumn(_ id: String, _ paths: JSValue) {
    guard sideEffectAllowed("invalidateColumn") else { return }
    guard columnIDs.contains(id) else {
      refuse("invalidateColumn: \(id) is not a column of this plugin")
      return
    }
    let affected: [String]?
    if paths.isUndefined || paths.isNull {
      affected = nil
    } else if let strings = ShallowJSValue.strings(paths, max: PluginCatalog.columnBatchCap) {
      affected = strings
    } else {
      refuse(
        "invalidateColumn: paths must be an array of at most \(PluginCatalog.columnBatchCap) strings"
      )
      return
    }
    services.invalidateColumn(pluginID, id, affected)
  }

  // MARK: Storage: the plugin's own `storage.json`, strings only

  func storageGet(_ key: String) -> String? { openStore()?.get(key) }

  func storageSet(_ key: String, _ value: String) {
    guard let store = openStore() else { return }
    do { try store.set(key, value) } catch let failure as PluginStorage.Failure {
      throwJS(failure.message)
    } catch {
      throwJS("storage: \(error.localizedDescription)")
    }
  }

  func storageRemove(_ key: String) {
    guard let store = openStore() else { return }
    do { try store.remove(key) } catch let failure as PluginStorage.Failure {
      throwJS(failure.message)
    } catch {
      throwJS("storage: \(error.localizedDescription)")
    }
  }

  func storageKeys() -> [String] { openStore()?.keys() ?? [] }

  /// The data folder is created on first use (like the tools' folders). A
  /// refusal (a link planted where the folder belongs) is an error into JS:
  /// there is no fallback path that would skip that check.
  private func openStore() -> PluginStorage? {
    if let storage { return storage }
    let folder: URL
    do {
      folder = try PluginSeatbelt.makeFolder(for: pluginID, in: toolSandbox.dataRoot)
    } catch {
      throwJS("storage: the data folder cannot be used (\(error))")
      return nil
    }
    let created = PluginStorage(dataFolder: folder)
    created.onDamagedFile = { [services, pluginID] message in
      services.log(pluginID, "warning", message)
    }
    storage = created
    return created
  }

  // MARK: Helpers

  /// The profile for this plugin's tools: its own data and temporary folders,
  /// the network only with `network.client`. Folders are (re)created per call,
  /// which is cheap and keeps a deleted folder from failing every later spawn.
  private func makeSeatbelt() throws -> PluginSeatbelt {
    try PluginSeatbelt(
      dataFolder: try PluginSeatbelt.makeFolder(for: pluginID, in: toolSandbox.dataRoot),
      temporaryFolder: try PluginSeatbelt.makeFolder(for: pluginID, in: toolSandbox.temporaryRoot),
      homeFolder: toolSandbox.homeFolder,
      allowsNetwork: grants.contains(.networkClient))
  }

  /// A folder, not a link to one and not a package: an app bundle handed to
  /// the system to show or open would be launched, not shown.
  private static func isPlainDirectory(_ path: String) -> Bool {
    let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [
      .isDirectoryKey, .isSymbolicLinkKey, .isPackageKey,
    ])
    return values?.isDirectory == true && values?.isSymbolicLink != true
      && values?.isPackage != true
  }

  /// Only a command, which the user started, may do something visible.
  private func sideEffectAllowed(_ call: String) -> Bool {
    switch currentCall {
    case .command:
      return true
    case .column:
      refuse("\(call): not from a column provider (columns are lookups, PLUGINS.md §6)")
    case .activation, nil:
      refuse("\(call): not while the script loads; call it from a command")
    }
    return false
  }

  private func takeOpenBudget(_ call: String) -> Bool {
    guard opensThisCall < Self.maxOpensPerCommand else {
      refuse("\(call): a command may open \(Self.maxOpensPerCommand) link or app")
      return false
    }
    opensThisCall += 1
    return true
  }

  private func require(_ permission: Permission) -> Bool {
    if grants.contains(permission) { return true }
    throwJS("PermissionDenied: \(permission.wireString) is not granted in manifest.json")
    onViolation?(permission.wireString)
    return false
  }

  /// An error into JS and a line in the plugin's log: a refused call is a
  /// plugin misbehaving, not a quiet failure.
  private func refuse(_ message: String) {
    throwJS(message)
    onViolation?(message)
  }

  private func throwJS(_ message: String) {
    guard let context else { return }
    context.exception = JSValue(newErrorFromMessage: message, in: context)
  }
}
