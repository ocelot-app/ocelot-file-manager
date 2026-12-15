import Foundation

/// One call at a time into a plugin whose runtime serves calls in order
/// (tier A runs every call on one serial queue). A caller waits HERE, before
/// its deadline starts: timed while it waits behind another call, a healthy
/// plugin clicked twice would look hung. Waiters go in arrival order.
@MainActor
final class PluginCallGate {
  /// Invariant: `waiters` is empty whenever `busy` is false.
  private var busy = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  func enter() async {
    guard busy else {
      busy = true
      return
    }
    await withCheckedContinuation { waiters.append($0) }
  }

  /// Hands the turn to the next waiter, or frees the gate.
  func leave() {
    guard !waiters.isEmpty else {
      busy = false
      return
    }
    waiters.removeFirst().resume()
  }
}
