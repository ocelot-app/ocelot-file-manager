import Foundation
import Observation

/// One installed plugin and its runtime state.
@MainActor
@Observable
public final class PluginRecord: Identifiable {
  public enum Status: Equatable, Sendable {
    case ok
    case incompatible(String)
    case unresponsive
    case autoDisabled
  }

  /// Why a plugin the user had turned on is off again until they turn it on anew.
  public enum Reconsent: Equatable, Sendable {
    case permissionsChanged
    case filesChanged
  }

  public static let maxStrikes = 3
  public static let maxLogLines = 200

  public let folderURL: URL
  public internal(set) var reconsent: Reconsent?
  /// The files the user agreed to (`PluginContentFingerprint`); nil while the
  /// plugin is off, or just turned on and its files are still being hashed.
  var consentedContent: String?
  /// Turning the plugin on: hashes its files and records the consent. A call
  /// waits for it before the runtime starts.
  var consentTask: Task<Void, Never>?
  public let manifest: PluginManifest
  /// Parsed once; the manifest was validated, so every string is known.
  public let grants: Set<Permission>
  public private(set) var status: Status
  public internal(set) var isEnabled: Bool
  public private(set) var strikes = 0
  /// Last `maxLogLines` log lines (level + message), newest last.
  public private(set) var log: [String] = []
  var runtime: (any PluginRuntime)?
  /// Queues calls for a runtime that serves them in order (PluginCatalog.dispatch).
  let callGate = PluginCallGate()
  /// Caps this plugin's notifications and log lines (any thread).
  let outputLimiter = PluginOutputLimiter()

  nonisolated public var id: String { manifest.id }
  public var canRun: Bool { isEnabled && status == .ok }

  init(folderURL: URL, manifest: PluginManifest, status: Status, isEnabled: Bool) {
    self.folderURL = folderURL
    self.manifest = manifest
    self.grants = Set(manifest.parsedPermissions ?? [])
    self.status = status
    self.isEnabled = isEnabled
  }

  func append(log line: String) {
    log.append(line)
    if log.count > Self.maxLogLines { log.removeFirst(log.count - Self.maxLogLines) }
  }

  /// `maxStrikes` strikes → auto-disabled. Returns true when this strike disabled the plugin.
  func addStrike(_ reason: String) -> Bool {
    strikes += 1
    append(log: "strike \(strikes)/\(Self.maxStrikes): \(reason)")
    guard strikes >= Self.maxStrikes else { return false }
    status = .autoDisabled
    isEnabled = false
    shutDownRuntime()
    return true
  }

  /// Its files cannot be checked against the consent (over the limits, or a
  /// link, a FIFO where a file belongs): it does not load until it is fixed.
  func refuse(_ reason: String) {
    status = .incompatible(reason)
    isEnabled = false
    shutDownRuntime()
  }

  func markUnresponsive() {
    status = .unresponsive
    append(log: "unresponsive: a call exceeded the timeout; dispatch stopped until reload")
  }

  func reset(enabled: Bool) {
    strikes = 0
    shutDownRuntime()
    isEnabled = enabled
    if status == .unresponsive || status == .autoDisabled { status = .ok }
  }

  /// Forgetting a runtime must also stop it: a tier-B child would otherwise keep
  /// running after "Disable", and a tier-A context would keep its JS handlers alive.
  func shutDownRuntime() {
    guard let running = runtime else { return }
    runtime = nil
    Task { await running.deactivate() }
  }
}
