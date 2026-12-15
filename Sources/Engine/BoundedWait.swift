import Foundation

/// Blocking file-system work for a caller that must answer synchronously:
/// Apple Events arrive on the main thread and expect their reply before the
/// handler returns. The work runs on a queue of its own; the caller waits at
/// most `timeout` and gets `FileSystemError.timedOut` after that. A hung call
/// (a dead network share) finishes later, unheard. Everyone else uses the
/// async APIs (`NetworkIO`, the loaders): this is the documented exception to
/// "no file I/O on the main thread", bounded by the timeout.
public enum BoundedWait {
  /// Concurrent, so one hung share cannot hold up a probe of another disk.
  private static let queue = DispatchQueue(
    label: "dev.ocelot.bounded-wait", qos: .userInitiated, attributes: .concurrent)

  public static func run<T>(
    timeout: Duration, path: String = "", _ work: @escaping @Sendable () throws -> T
  ) throws -> T {
    let box = OutcomeBox<T>()
    let done = DispatchSemaphore(value: 0)
    queue.async {
      box.store(Result { try work() })
      done.signal()
    }
    guard done.wait(timeout: .now() + timeout.timeInterval) == .success, let outcome = box.take()
    else { throw FileSystemError.timedOut(path: path) }
    return try outcome.get()
  }

  /// The worker writes, the waiter reads once; the lock orders the two.
  private final class OutcomeBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    // Guarded by `lock`.
    private var outcome: Result<T, Error>?

    func store(_ value: Result<T, Error>) {
      lock.lock()
      outcome = value
      lock.unlock()
    }

    func take() -> Result<T, Error>? {
      lock.lock()
      defer { lock.unlock() }
      return outcome
    }
  }
}
