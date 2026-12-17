import Foundation
import JavaScriptCore

/// Tier A: one JSContext per plugin, confined to ONE serial queue. Every call
/// hops there and returns plain Codable data — never a JSValue, which is only
/// safe on its context's queue.
/// Created lazily on first dispatch; never evaluated at app launch.
public final class JSPluginRuntime: PluginRuntime, @unchecked Sendable {
  // @unchecked: all mutable state below is touched only on `queue`.
  public let manifest: PluginManifest
  private let folderURL: URL
  private let services: HostServices
  private let queue: DispatchQueue
  private var context: JSContext?
  private var bridge: HostBridge?
  /// Tools the script spawns run under the plugin's Seatbelt profile and write
  /// only to `<dataRoot>/<id>` and `<temporaryRoot>/<id>`.
  private let dataRoot: URL
  private let temporaryRoot: URL
  private let sandboxLauncherPath: String
  /// A script larger than this is not a plugin anyone wrote by hand; it is
  /// read into memory whole, so it is refused before reading.
  static let maxEntryBytes = 4 * 1_024 * 1_024

  public init(
    manifest: PluginManifest, folderURL: URL, services: HostServices,
    environment: RuntimeEnvironment = RuntimeEnvironment()
  ) {
    self.manifest = manifest
    self.folderURL = folderURL
    self.services = services
    self.dataRoot = environment.dataRoot(besidePluginFolder: folderURL)
    self.temporaryRoot = environment.temporaryRoot
    self.sandboxLauncherPath = environment.sandboxLauncherPath
    self.queue = DispatchQueue(label: "dev.ocelot.plugin.\(manifest.id)")
  }

  /// Loads the script now instead of on the first call.
  func activate() async throws {
    try await onQueue { try self.activateSync() }
  }

  /// Every call runs on `queue`, one after another.
  public var servesCallsInOrder: Bool { true }

  public func execute(_ command: CommandID, context: CommandContext) async throws {
    try await onQueue {
      try self.activateSync()
      guard let bridge = self.bridge, let jsContext = self.context else {
        throw PluginError.scriptError("no context")
      }
      guard let handler = bridge.handlers[command.rawValue] else {
        throw PluginError.noHandler(command.rawValue)
      }
      bridge.beginCall(.command, context: context)
      defer { bridge.endCall() }
      let argument = try Self.jsObject(from: context, in: jsContext)
      jsContext.exception = nil
      handler.call(withArguments: [argument])
      if let exception = jsContext.exception {
        let message = exception.toString() ?? "unknown error"
        jsContext.exception = nil
        throw PluginError.scriptError(message)
      }
    }
  }

  /// One batched call: `fn(paths, ctx)` returns `{path: string | {symbol, color} | null}`.
  /// Converted to plain ColumnValues on the plugin's queue; never returns a JSValue.
  public func columnValues(_ column: ColumnID, paths: [String], context: CommandContext)
    async throws -> [String: ColumnValue]
  {
    let toolTimeout = await PluginCatalog.effectiveColumnTimeout * HostBridge.columnSpawnShare
    return try await onQueue {
      try self.activateSync()
      guard let bridge = self.bridge, let jsContext = self.context else {
        throw PluginError.scriptError("no context")
      }
      guard let provider = bridge.columnProviders[column.rawValue] else {
        throw PluginError.noHandler(column.rawValue)
      }
      bridge.beginCall(.column, context: context, toolTimeout: toolTimeout)
      defer { bridge.endCall() }
      let ctxObject = try Self.jsObject(from: context, in: jsContext)
      jsContext.exception = nil
      let result = provider.call(withArguments: [paths, ctxObject])
      if let exception = jsContext.exception {
        let message = exception.toString() ?? "unknown error"
        jsContext.exception = nil
        throw PluginError.scriptError(message)
      }
      guard let result, !result.isUndefined, !result.isNull else { return [:] }
      guard result.isObject, !result.isArray else {
        throw PluginError.scriptError("column provider must return an object {path: value}")
      }
      return ShallowJSValue.columnValues(result, paths: paths)
    }
  }

  public func deactivate() async {
    try? await onQueue {
      self.bridge?.releaseHandlers()
      self.bridge = nil
      self.context = nil
    }
  }

  // MARK: Queue-confined internals

  /// The context's name, the `ocelot` host object (with `ocelot.storage`),
  /// `console.log`, and the handlers that log violations and exceptions.
  private func installHost(_ bridge: HostBridge, in jsContext: JSContext) {
    jsContext.name = manifest.id
    bridge.context = jsContext
    // Violations and exceptions are LOGGED here; strikes are counted once, by the
    // catalog, when the error surfaces from execute()/activate() (a denial the
    // plugin catches is not a strike — PLUGINS.md §7).
    bridge.onViolation = { [services, id = manifest.id] message in
      services.log(id, "warning", "denied: \(message)")
    }
    // Installing a handler REPLACES the default behavior of storing the exception
    // in `context.exception`; store it ourselves so callers can detect failures.
    jsContext.exceptionHandler = { [services, id = manifest.id] ctx, exception in
      ctx?.exception = exception
      services.log(id, "error", exception?.toString() ?? "unknown")
    }
    jsContext.setObject(bridge, forKeyedSubscript: "ocelot" as NSString)
    // console.log → plugin log
    let consoleLog: @convention(block) (String) -> Void = { [services, id = manifest.id] text in
      services.log(id, "info", text)
    }
    jsContext.evaluateScript("var console = {};")
    jsContext.objectForKeyedSubscript("console")?.setObject(
      consoleLog, forKeyedSubscript: "log" as NSString)
    // `ocelot.storage.*` is a thin JS face over the bridge's flat methods.
    jsContext.evaluateScript(
      """
      ocelot.storage = {
        get: function (key) { return ocelot.storageGet(key); },
        set: function (key, value) { ocelot.storageSet(key, value); },
        remove: function (key) { ocelot.storageRemove(key); },
        keys: function () { return ocelot.storageKeys(); }
      };
      """)
  }

  private func activateSync() throws {
    guard context == nil else { return }
    let grants = Set(manifest.parsedPermissions ?? [])
    let tools = ToolSandbox(
      dataRoot: dataRoot, temporaryRoot: temporaryRoot, launcherPath: sandboxLauncherPath)
    let bridge = HostBridge(
      pluginID: manifest.id, pluginName: manifest.name, grants: grants, services: services,
      toolSandbox: tools,
      columnIDs: Set(manifest.columns.map(\.id.rawValue)))
    guard let jsContext = JSContext() else {
      throw PluginError.scriptError("JSContext unavailable")
    }
    installHost(bridge, in: jsContext)

    let entryURL = folderURL.appendingPathComponent(manifest.entry)
    let source = try Self.readEntry(entryURL, name: manifest.entry)
    jsContext.exception = nil
    // The top level runs with no command and no folder: it registers
    // handlers; anything visible (notify, spawn, opening) is refused there.
    bridge.beginActivation()
    jsContext.evaluateScript(source, withSourceURL: entryURL)
    bridge.endCall()
    if let exception = jsContext.exception {
      let message = exception.toString() ?? "unknown"
      jsContext.exception = nil
      // Handlers registered before the throw hold the context through the
      // bridge: release them, or each failed activation leaks a JSContext.
      bridge.releaseHandlers()
      throw PluginError.scriptError(message)
    }
    self.bridge = bridge
    self.context = jsContext
  }

  /// The entry as text: a regular file, not a link, at most `maxEntryBytes`
  /// (a FIFO would block the queue, a link may point anywhere).
  static func readEntry(_ url: URL, name: String) throws -> String {
    guard
      let values = try? url.resourceValues(forKeys: [
        .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
      ]),
      values.isRegularFile == true, values.isSymbolicLink != true,
      let size = values.fileSize, size <= maxEntryBytes
    else {
      throw PluginError.scriptError(
        "entry file \(name) is missing, not a regular file, or larger than \(maxEntryBytes) bytes")
    }
    guard let source = try? String(contentsOf: url, encoding: .utf8) else {
      throw PluginError.scriptError("entry file \(name) is not UTF-8")
    }
    return source
  }

  private func onQueue<T: Sendable>(_ body: @escaping () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
      queue.async {
        do { continuation.resume(returning: try body()) } catch {
          continuation.resume(throwing: error)
        }
      }
    }
  }

  /// CommandContext → JS object via the JSON bridge (plain data only).
  static func jsObject(from context: CommandContext, in jsContext: JSContext) throws -> JSValue {
    let data = try JSONEncoder().encode(context)
    let object = try JSONSerialization.jsonObject(with: data)
    return JSValue(object: object, in: jsContext)
  }
}
