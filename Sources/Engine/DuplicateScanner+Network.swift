import Foundation

extension DuplicateScanner {
  /// A walk or a read on a share that gives no sign of life for this long is
  /// taken for a server that stopped answering; one that goes on is let be,
  /// however long it takes.
  static let stallLimit: Duration = .seconds(60)
  /// The longest walk of a share, a bound for the timer behind it only.
  static let longestListing: Duration = .seconds(24 * 3_600)
  /// Slower than any share in use: with the size it bounds one file's read.
  private static let slowestRead: Int64 = 32 * 1_024

  static func longestRead(bytes: Int64) -> Duration {
    stallLimit + .seconds(bytes / slowestRead)
  }

  /// Runs blocking work on a share off the cooperative pool. The work calls
  /// `pulse.beat()` as it goes; without a beat for `limit` the caller gets
  /// `timedOut`. Cancelling the caller resumes it at once, and the work ends
  /// at its next beat.
  static func untilStalled<T: Sendable>(
    limit: Duration, atMost longest: Duration, path: String,
    _ work: @escaping @Sendable (Pulse) throws -> T
  ) async throws -> T {
    let pulse = Pulse()
    let job = Task { try await NetworkIO.run(timeout: longest, path: path) { try work(pulse) } }
    let watchdog = Task {
      while !Task.isCancelled {
        try? await Task.sleep(for: limit / 4)
        guard !Task.isCancelled, pulse.idle > limit else { continue }
        pulse.stop(stalled: true)
        job.cancel()
        return
      }
    }
    defer { watchdog.cancel() }
    return try await withTaskCancellationHandler {
      do {
        return try await job.value
      } catch is CancellationError where pulse.hasStalled {
        throw FileSystemError.timedOut(path: path)
      }
    } onCancel: {
      pulse.stop(stalled: false)
      job.cancel()
    }
  }

  /// The sign of life of work on another thread, and the way to end it.
  final class Pulse: @unchecked Sendable {
    // Written by the working thread, read by the watching one: all guarded by `lock`.
    private let lock = NSLock()
    private var last = ContinuousClock.now
    private var stopped = false
    private var stalled = false

    /// The work goes on. Throws once nobody waits for it any more.
    func beat() throws {
      lock.lock()
      defer { lock.unlock() }
      if stopped { throw CancellationError() }
      last = .now
    }

    func stop(stalled: Bool) {
      lock.lock()
      defer { lock.unlock() }
      guard !stopped else { return }
      stopped = true
      self.stalled = stalled
    }

    var idle: Duration {
      lock.lock()
      defer { lock.unlock() }
      return last.duration(to: .now)
    }

    var hasStalled: Bool {
      lock.lock()
      defer { lock.unlock() }
      return stalled
    }
  }
}
