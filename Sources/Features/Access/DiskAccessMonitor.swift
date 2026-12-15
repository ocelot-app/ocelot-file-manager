import Foundation
import Observation

/// Whether Ocelot has Full Disk Access, for the whole app: the folder-size
/// switch, the welcome window and Settings read this one answer. The probe
/// runs off the main actor at launch and whenever the app becomes active,
/// because the user grants the access in System Settings while Ocelot waits.
@MainActor
@Observable
final class DiskAccessMonitor {
  /// nil until the first probe answers.
  private(set) var hasFullDiskAccess: Bool?
  /// Called on the main actor whenever the answer changes.
  @ObservationIgnored var onChange: ((Bool) -> Void)?

  @ObservationIgnored private let probe: @Sendable () -> Bool
  /// Probes overlap when the app is activated quickly: only the newest may land.
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var activationObserver: NSObjectProtocol?

  /// `probe` lists folders under ~/Library and may block: it never runs on the
  /// main actor. Tests pass their own and leave `observesActivation` off.
  init(
    probe: @escaping @Sendable () -> Bool = { FSAccess.hasFullDiskAccess() },
    observesActivation: Bool = true
  ) {
    self.probe = probe
    guard observesActivation else { return }
    activationObserver = NotificationCenter.default.addObserver(
      forName: AppLifecycle.didBecomeActive, object: nil, queue: .main
    ) { [weak self] _ in
      Task { @MainActor in await self?.refresh() }
    }
  }

  /// Probes now and returns the answer; a probe started later wins over this one.
  @discardableResult
  func refresh() async -> Bool {
    generation += 1
    let started = generation
    let granted = await Task.detached(priority: .userInitiated) { [probe] in probe() }.value
    guard started == generation else { return hasFullDiskAccess ?? granted }
    if granted != hasFullDiskAccess {
      hasFullDiskAccess = granted
      onChange?(granted)
    }
    return granted
  }

  func retire() {
    if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
    activationObserver = nil
  }
}
