import Foundation

/// Paces the listings that changes on the disk ask for, for one folder.
/// Changes come in bursts and can go on for minutes (a long copy, a build), so:
/// - a burst asks for one listing, `debounce` after its last change, but never
///   later than `maxLatency` after its first;
/// - a listing that runs is left to finish. Starting anew on every change
///   would show nothing at all where listing takes longer than the pause
///   between two changes. What came meanwhile asks for one more afterwards.
@MainActor
final class ReloadPacer {
  nonisolated static let maxLatency: Duration = .seconds(1)

  private let debounce: Duration
  private let maxLatency: Duration
  private var burstBegan: ContinuousClock.Instant?
  private var waiting: Task<Void, Never>?
  private var isListing = false
  private var afterListing: (@MainActor () -> Void)?

  init(debounce: Duration = DirectoryWatcher.debounce, maxLatency: Duration = maxLatency) {
    self.debounce = debounce
    self.maxLatency = maxLatency
  }

  /// Something changed: `reload` runs once the burst is over, or due.
  func changed(_ reload: @escaping @MainActor () -> Void) {
    guard !isListing else {
      afterListing = reload
      return
    }
    let now = ContinuousClock.now
    let began = burstBegan ?? now
    burstBegan = began
    waiting?.cancel()
    let due = min(now + debounce, began + maxLatency)
    waiting = Task { [weak self] in
      try? await Task.sleep(until: due, clock: .continuous)
      guard !Task.isCancelled, let self else { return }
      self.burstBegan = nil
      self.waiting = nil
      reload()
    }
  }

  /// A listing starts, for whatever reason: it will see every change made so far.
  func listingBegan() {
    forgetChanges()
    isListing = true
  }

  /// The newest listing ended, well or badly. One that a newer listing
  /// replaced must not call this: the newer one still runs.
  func listingEnded() {
    isListing = false
    guard let reload = afterListing else { return }
    afterListing = nil
    changed(reload)
  }

  /// The folder was left, or nobody looks at it any more.
  func forgetChanges() {
    waiting?.cancel()
    waiting = nil
    burstBegan = nil
    afterListing = nil
  }
}
