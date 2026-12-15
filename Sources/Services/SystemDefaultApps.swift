import AppKit
import UniformTypeIdentifiers

/// The real default app per type (Launch Services through NSWorkspace). Finder reads the same settings, so Ocelot and
/// Finder always agree. Blocking: called from detached tasks only.
struct SystemDefaultApps: DefaultAppStore {
  /// "Change All" may show the system's confirmation; the user takes their time.
  static let answerTimeout: DispatchTimeInterval = .seconds(300)

  func current(forType type: String) -> URL? {
    UTType(type).flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) }
  }

  func set(_ app: URL, forType type: String) throws {
    guard let utType = UTType(type) else { throw DefaultAppError.failed("unknown type \(type)") }
    let done = DispatchSemaphore(value: 0)
    let outcome = Outcome()
    let finish: @Sendable (Error?) -> Void = { error in
      outcome.store(error)
      done.signal()
    }
    NSWorkspace.shared.setDefaultApplication(at: app, toOpen: utType, completion: finish)
    guard done.wait(timeout: .now() + Self.answerTimeout) == .success else {
      throw DefaultAppError.failed(String(localized: "The system did not answer."))
    }
    if let error = outcome.error { throw Self.classify(error) }
  }

  /// Saying no to the system's question is not a failure to report.
  static func classify(_ error: Error) -> DefaultAppError {
    let ns = error as NSError
    if ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError { return .declined }
    return .failed(ns.localizedDescription)
  }

  /// The completion handler's error, handed from its queue to the waiting caller.
  private final class Outcome: @unchecked Sendable {
    private let lock = NSLock()
    // Guarded by `lock`: written once by the completion handler, read after the signal.
    private var stored: Error?
    func store(_ error: Error?) {
      lock.lock()
      stored = error
      lock.unlock()
    }
    var error: Error? {
      lock.lock()
      defer { lock.unlock() }
      return stored
    }
  }
}
