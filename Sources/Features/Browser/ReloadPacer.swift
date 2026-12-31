import Foundation

/// Paces the listings that changes on the disk ask for, for one folder.
/// Changes come in bursts and can go on for minutes (a long copy, a build), so:
/// - a burst asks for one listing, `debounce` after its last change, but never
///   later than `maxLatency` after its first;
/// - a listing that runs is left to finish. Starting anew on every change
///   would show nothing at all where listing takes longer than the pause
///   between two changes. What came meanwhile asks for one more afterwards;
/// - after a listing comes a rest as long as the listing took: a big folder
///   that never stops changing would else keep the processor busy for good.
@MainActor
final class ReloadPacer {
  nonisolated static let maxLatency: Duration = .seconds(1)
  /// One listing that hung for a while must not hide the next changes as long.
  nonisolated static let longestRest: Duration = .seconds(5)

  private let debounce: Duration
  private let maxLatency: Duration
  private var burstBegan: ContinuousClock.Instant?
  private var waiting: Task<Void, Never>?
  private var isListing = false
  private var listingStart: ContinuousClock.Instant?
  private var restsUntil: ContinuousClock.Instant?
  private var afterListing: (@MainActor () -> Void)?

  init(debounce: Duration = DirectoryWatcher.debounce, maxLatency: Duration = maxLatency) {
    self.debounce = debounce
    self.maxLatency = maxLatency
  }

  /// The disk changed and no listing has shown it yet.
  var hasUnlistedChanges: Bool { waiting != nil || afterListing != nil }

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
    let due = max(min(now + debounce, began + maxLatency), restsUntil ?? now)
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
    listingStart = .now
  }

  /// The newest listing ended, well or badly. One that a newer listing
  /// replaced must not call this: the newer one still runs.
  func listingEnded() {
    isListing = false
    if let listingStart {
      let now = ContinuousClock.now
      restsUntil = now + min(listingStart.duration(to: now), Self.longestRest)
    }
    listingStart = nil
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
    restsUntil = nil
  }
}
