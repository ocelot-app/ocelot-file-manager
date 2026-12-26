import Foundation

/// A copy from or to a network volume runs on a thread of its own while the
/// operation waits for it: a server that stops answering holds a read in the
/// kernel for minutes, where no `copyfile` callback can see Cancel. On
/// Cancel the wait ends at once; the abandoned copy quits at its next
/// callback, when the read returns, and cleans up as any cancelled copy does.
extension FileCopier {
  /// How often the wait looks at Cancel: often enough to feel immediate.
  static let cancelPollInterval: DispatchTimeInterval = .milliseconds(100)

  /// Concurrent, so a copy abandoned on a dead server never holds up the next one.
  private static let networkQueue = DispatchQueue(
    label: "dev.ocelot.network-copy", qos: .userInitiated, attributes: .concurrent)

  /// The mount table is the kernel's cached list: asking it reaches no server.
  static func involvesNetwork(_ source: URL, _ target: URL) -> Bool {
    MountTable.shared.isNetwork(source)
      || MountTable.shared.isNetwork(target.deletingLastPathComponent())
  }

  /// Runs `work` with a copier that watches a stop flag, on the network
  /// queue, and waits here, on the calling task's thread. A copy that ends
  /// as Cancel comes is reported as it ended, not as cancelled: its item exists.
  @discardableResult
  func runAbandoningOnCancel<Value>(
    _ work: @escaping @Sendable (FileCopier) throws -> Value
  ) throws -> Value {
    let stop = OneShotGate()
    let worker = FileCopier(clones: clones, reportInterval: reportInterval, stop: stop)
    let finished = DispatchSemaphore(value: 0)
    let outcome = CopyOutcome<Value>()
    Self.networkQueue.async {
      outcome.store(Result { try work(worker) })
      finished.signal()
    }
    while finished.wait(timeout: .now() + Self.cancelPollInterval) == .timedOut {
      guard Task.isCancelled else { continue }
      _ = stop.claim()
      guard finished.wait(timeout: .now()) == .success else { throw CancellationError() }
      break
    }
    // Signalled only after the result was stored.
    guard let result = outcome.result else { throw CancellationError() }
    return try result.get()
  }
}

/// The copy's result, handed from the network queue to the waiting thread.
private final class CopyOutcome<Value>: @unchecked Sendable {
  private let lock = NSLock()
  // Guarded by `lock`; written once, by the copying thread.
  private var stored: Result<Value, Error>?

  func store(_ result: Result<Value, Error>) {
    lock.lock()
    stored = result
    lock.unlock()
  }

  var result: Result<Value, Error>? {
    lock.lock()
    defer { lock.unlock() }
    return stored
  }
}
