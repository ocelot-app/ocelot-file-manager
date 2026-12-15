import Foundation

/// Holds whoever waits on it until the test lets them go, whether or not the
/// waiting task was cancelled meanwhile. A step of the code under test stays
/// "in progress" for exactly as long as the test needs: no sleep stands in
/// for it.
final class TestGate: @unchecked Sendable {
  private let lock = NSLock()
  // Guarded by `lock`.
  private var released = false
  private var waiting: CheckedContinuation<Void, Never>?

  func wait() async {
    await withCheckedContinuation { continuation in
      lock.lock()
      if released {
        lock.unlock()
        continuation.resume()
        return
      }
      waiting = continuation
      lock.unlock()
    }
  }

  func release() {
    lock.lock()
    released = true
    let continuation = waiting
    waiting = nil
    lock.unlock()
    continuation?.resume()
  }
}
