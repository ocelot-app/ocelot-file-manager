import Foundation

/// Calling into plugins: one deadline per call, one place that decides what
/// a failure means (a strike, a pause, a disable).
extension PluginCatalog {
  /// `command` is the qualified id (`plugin:<plugin>/<command>`); the plugin
  /// receives its own id.
  public func execute(_ command: CommandID, context: CommandContext) async {
    guard let entry = activeCommands.first(where: { $0.qualifiedID == command }) else { return }
    let plugin = entry.plugin
    let id = entry.declared.id
    let visibleContext = Self.contextVisible(to: plugin, for: id, context: context)
    _ = await dispatch(to: plugin, base: Self.effectiveTimeout, what: "running \(id.rawValue)") {
      try await $0.execute(id, context: visibleContext)
    }
  }

  /// Runs `call` on the plugin's runtime with a deadline of `base` seconds
  /// (plus the startup allowance of a runtime still starting); a failure is
  /// handled here. A runtime that serves calls in order is entered one call
  /// at a time through the plugin's gate, and the deadline starts once the
  /// call's turn comes. Nil when the call failed or the plugin stopped being
  /// runnable while the call waited (a hang before it: no second strike).
  func dispatch<T: Sendable>(
    to plugin: PluginRecord, base: TimeInterval, what: String,
    _ call: @escaping @Sendable (any PluginRuntime) async throws -> T
  ) async -> T? {
    // A plugin disabled meanwhile gets no fresh runtime just to be asked how it queues.
    guard plugin.canRun else { return nil }
    // A runtime starts only for the files the user turned the plugin on with.
    guard await checkContent(of: plugin) else { return nil }
    let inOrder = runtime(for: plugin).servesCallsInOrder
    if inOrder { await plugin.callGate.enter() }
    defer { if inOrder { plugin.callGate.leave() } }
    // A column call for a folder the pane already left was cancelled while it
    // waited: running it now would only delay the visible folder's call.
    guard plugin.canRun, !Task.isCancelled else { return nil }
    let (runtime, budget) = runtimeAndBudget(for: plugin, base: base)
    do {
      return try await withTimeout(budget) { try await call(runtime) }
    } catch {
      handleFailure(error, of: plugin, runtime: runtime, budget: budget, what: what)
      return nil
    }
  }

  /// `selection.read` is implied for commands that require a selection and must
  /// be granted explicitly otherwise (PLUGINS.md §4); without it the plugin gets
  /// the folder but not the selected paths.
  static func contextVisible(
    to plugin: PluginRecord, for command: CommandID, context: CommandContext
  ) -> CommandContext {
    let descriptor = plugin.manifest.commands.first { $0.id == command }
    let requiresSelection = (descriptor?.availability.minSelection ?? 0) >= 1
    if requiresSelection || plugin.grants.contains(.selectionRead) { return context }
    var stripped = context
    stripped.selectionPaths = []
    return stripped
  }

  /// A call made while the runtime is still starting gets the startup allowance
  /// on top of its budget, so a tier-B handshake is not mistaken for a hung call
  /// — for the caller that triggered the launch AND for callers that joined it.
  func runtimeAndBudget(for plugin: PluginRecord, base: TimeInterval) -> (
    runtime: any PluginRuntime, budget: TimeInterval
  ) {
    let runtime = self.runtime(for: plugin)
    return (runtime, runtime.isReady ? base : base + runtime.startupAllowance)
  }

  /// The plugin's runtime, made on first use.
  private func runtime(for plugin: PluginRecord) -> any PluginRuntime {
    plugin.runtime ?? makeRuntime(for: plugin)
  }

  private func makeRuntime(for plugin: PluginRecord) -> any PluginRuntime {
    let runtime: any PluginRuntime
    var services = self.services.limited(by: plugin.outputLimiter)
    services.invalidateColumn = { [weak self] pluginID, column, paths in
      Task { @MainActor in
        await self?.pluginInvalidatedColumn(pluginID, column: column, paths: paths)
      }
    }
    services.confirmFiles = { [weak self, weak plugin] in
      guard let self, let plugin else { return false }
      return await self.verifyFiles(of: plugin)
    }
    if let factory = runtimeFactory {
      runtime = factory(plugin.manifest, plugin.folderURL, services)
    } else if plugin.manifest.runtime == .process {
      runtime = ProcessPluginRuntime(
        manifest: plugin.manifest, folderURL: plugin.folderURL, services: services,
        environment: RuntimeEnvironment(temporaryRoot: temporaryRoot))
    } else {
      runtime = JSPluginRuntime(
        manifest: plugin.manifest, folderURL: plugin.folderURL, services: services,
        environment: RuntimeEnvironment(temporaryRoot: temporaryRoot))
    }
    plugin.runtime = runtime
    return runtime
  }

  /// One place decides what a failed call means:
  /// - timeout, tier A: the JSContext cannot be stopped → paused as unresponsive (plus a strike);
  /// - timeout, tier B: the worker was terminated and relaunches on the next call → a strike;
  /// - transport closed: another call's timeout already killed the worker → logged, no strike;
  /// - anything else: a strike.
  func handleFailure(
    _ error: Error, of plugin: PluginRecord, runtime: any PluginRuntime,
    budget: TimeInterval, what: String
  ) {
    switch error {
    case PluginError.timeout where runtime.restartsAfterTimeout:
      strike(
        plugin,
        reason: "timeout: \(what) exceeded \(budget) s — process terminated, relaunches on next use"
      )
    case PluginError.timeout:
      plugin.markUnresponsive()
      // The third strike disables for good (consent withdrawn, columns
      // dropped); before that the plugin is only paused until reload.
      if !strike(plugin, reason: "timeout: \(what) exceeded \(budget) s") {
        onNotice?(
          String(
            localized:
              "Plugin “\(NameDirection.isolated(plugin.manifest.name))” stopped responding and was paused."
          ))
        onChange?()
      }
    case PluginError.crashed(let status):
      strike(plugin, reason: "\(what) failed: the worker exited with status \(status)")
    case RPCError.transportClosed:
      plugin.append(log: "\(what) was dropped: the worker had been terminated")
    case PluginError.filesChanged:
      // Not the plugin's fault: the catalog turned it off and logged why.
      break
    default:
      let reason = (error as? PluginError).map { "\($0)" } ?? error.localizedDescription
      strike(plugin, reason: "\(what) failed: \(reason)")
    }
  }

  /// Counts a strike against `plugin`; the last one disables it for good.
  /// True when this strike disabled the plugin.
  @discardableResult
  private func strike(_ plugin: PluginRecord, reason: String) -> Bool {
    guard plugin.addStrike(reason) else { return false }
    // Withdrawn for good: a rescan or the next launch must not give a
    // crash-looping plugin three fresh strikes.
    storeConsent(nil, for: plugin.id)
    dropColumns(of: plugin)
    onNotice?(
      String(
        localized:
          "Plugin “\(NameDirection.isolated(plugin.manifest.name))” was disabled after repeated errors."
      ))
    onChange?()
    return true
  }
}
