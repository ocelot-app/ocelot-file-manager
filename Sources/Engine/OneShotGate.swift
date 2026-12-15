import Foundation

/// Lets exactly one of several racing completions through. Lock-based so the
/// claim works synchronously from GCD threads as well as from tasks.
public final class OneShotGate: @unchecked Sendable {
  private let lock = NSLock()
  // Guarded by `lock`.
  private var claimed = false

  public init() {}

  /// True for the first caller only.
  public func claim() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    if claimed { return false }
    claimed = true
    return true
  }

  /// Whether some caller claimed it already (a deadline that fired, say).
  public var isClaimed: Bool {
    lock.lock()
    defer { lock.unlock() }
    return claimed
  }
}
