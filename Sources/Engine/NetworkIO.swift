import Foundation

/// Runs blocking file-system work against network volumes on a dedicated
/// queue with a timeout. A hung SMB `getdirentries` otherwise pins a thread of
/// the cooperative pool (≈ one per core) for minutes; GCD threads are cheap and
/// disposable. The caller is resumed exactly once: by the result, by the
/// timeout, or by cancellation — whichever comes first. A hung call finishes
/// later, unheard.
public enum NetworkIO {
  /// Concurrent so one dead server cannot block listings of another.
  private static let queue = DispatchQueue(
    label: "dev.ocelot.network-io", qos: .userInitiated,
    attributes: .concurrent)

  /// Default listing budget: long enough for a slow share, short enough that a
  /// dead one is reported within a wait the user accepts.
  public static let listingTimeout: Duration = .seconds(30)
  /// Budget for cheap stats (writable? capacity?) that still need the server.
  public static let statTimeout: Duration = .seconds(10)

  public static func run<T: Sendable>(
    timeout: Duration, path: String = "",
    _ work: @escaping @Sendable () throws -> T
  ) async throws -> T {
    let gate = OneShotGate()
    let resumeOnce = ResumeBox<T>()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        resumeOnce.set(continuation)
        queue.async {
          let outcome = Result { try work() }
          if gate.claim() { resumeOnce.resume(with: outcome) }
        }
        // Not cancelled when the work wins: the gate is already claimed then,
        // and the late timer does nothing.
        queue.asyncAfter(deadline: .now() + timeout.timeInterval) {
          if gate.claim() { resumeOnce.resume(throwing: FileSystemError.timedOut(path: path)) }
        }
      }
    } onCancel: {
      if gate.claim() { resumeOnce.resume(throwing: CancellationError()) }
    }
  }

  /// Holds the continuation so the cancellation handler (which may run before
  /// the continuation exists) and the completion paths share it safely.
  private final class ResumeBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var earlyError: Error?

    func set(_ continuation: CheckedContinuation<T, Error>) {
      lock.lock()
      if let earlyError {
        lock.unlock()
        continuation.resume(throwing: earlyError)
        return
      }
      self.continuation = continuation
      lock.unlock()
    }

    func resume(with outcome: Result<T, Error>) {
      lock.lock()
      let waiting = continuation
      continuation = nil
      if waiting == nil, case .failure(let error) = outcome { earlyError = error }
      lock.unlock()
      waiting?.resume(with: outcome)
    }

    func resume(throwing error: Error) { resume(with: .failure(error)) }
  }
}

extension Duration {
  var timeInterval: TimeInterval {
    let parts = components
    return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
  }
}
