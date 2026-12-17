import Foundation

/// Side effects the host performs on a plugin's behalf. The app injects the real
/// ones (toast on the main actor, NSWorkspace open); tests inject recorders.
public struct HostServices: Sendable {
  /// A plugin's notice, with the plugin's name filled in by the runtime.
  public var notify: @Sendable (PluginNotice) -> Void
  public var openURL: @Sendable (URL) -> Void
  public var log: @Sendable (_ pluginID: String, _ level: String, _ message: String) -> Void
  /// Opens `folder` in the app with `bundleID` (`app.open`);
  /// false when no such app is installed.
  public var openInApp: @Sendable (_ bundleID: String, _ folder: URL) -> Bool
  /// A plugin's values for one of ITS columns changed: for
  /// `paths`, or every path when nil. The catalog installs this; the app never does.
  public var invalidateColumn:
    @Sendable (_ pluginID: String, _ column: String, _ paths: [String]?) -> Void
  /// Asked before a tier-B worker starts, the first time and after every
  /// crash or timeout: true when the plugin's files are still the ones the
  /// user consented to. The catalog installs this; without it no worker starts.
  public var confirmFiles: @Sendable () async -> Bool

  public init(
    notify: @escaping @Sendable (PluginNotice) -> Void,
    openURL: @escaping @Sendable (URL) -> Void,
    log: @escaping @Sendable (String, String, String) -> Void,
    openInApp: @escaping @Sendable (String, URL) -> Bool = { _, _ in false },
    invalidateColumn: @escaping @Sendable (String, String, [String]?) -> Void = { _, _, _ in },
    confirmFiles: @escaping @Sendable () async -> Bool = { false }
  ) {
    self.notify = notify
    self.openURL = openURL
    self.log = log
    self.openInApp = openInApp
    self.invalidateColumn = invalidateColumn
    self.confirmFiles = confirmFiles
  }
}

public enum PluginError: Error, Equatable, Sendable {
  case noHandler(String)
  case timeout
  case scriptError(String)
  /// A tier-B worker exited on its own (PLUGINS.md §7 counts this as a strike).
  case crashed(status: Int32)
  /// The plugin's files changed since the user turned it on: the catalog has
  /// turned it off, and no worker was started.
  case filesChanged
}

/// Runs `operation` with a deadline. A timed-out operation keeps running
/// unheard (JS cannot be preempted); the continuation resumes exactly once.
func withTimeout<T: Sendable>(
  _ seconds: TimeInterval,
  _ operation: @escaping @Sendable () async throws -> T
) async throws -> T {
  let gate = OneShotGate()
  return try await withCheckedThrowingContinuation { continuation in
    Task {
      do {
        let value = try await operation()
        if gate.claim() { continuation.resume(returning: value) }
      } catch {
        if gate.claim() { continuation.resume(throwing: error) }
      }
    }
    Task {
      try? await Task.sleep(for: .seconds(seconds))
      if gate.claim() { continuation.resume(throwing: PluginError.timeout) }
    }
  }
}
