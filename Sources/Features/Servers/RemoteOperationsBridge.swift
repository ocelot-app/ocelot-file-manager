import Foundation

/// Renames and moves on a server for the UndoStack: synchronous
/// over the async providers, waited for on the undo's own thread — never
/// the main actor — and bounded by the clients' request timeouts.
struct RemoteOperationsBridge: RemoteFileOperations {
  let providers: [String: any FileSystemProvider]

  init(_ providers: [any FileSystemProvider]) {
    self.providers = Dictionary(
      providers.map { ($0.scheme, $0) }, uniquingKeysWith: { first, _ in first })
  }

  private func provider(for url: URL) throws -> any FileSystemProvider {
    guard let provider = providers[url.scheme ?? ""] else {
      throw FileSystemError.noProvider(scheme: url.scheme ?? "")
    }
    return provider
  }

  func rename(_ url: URL, to name: String) throws -> URL {
    let provider = try provider(for: url)
    return try Self.wait { try await provider.rename(url, to: name) }
  }

  func moveItem(_ url: URL, into dir: URL, preferredName: String?) throws -> URL {
    let provider = try provider(for: url)
    guard url.scheme == dir.scheme, url.host == dir.host else {
      throw FileSystemError.unsupported(String(localized: "Items stay on their server."))
    }
    guard let record = try Self.wait({ try await provider.move([url], into: dir) }).first else {
      return url
    }
    if let preferredName, preferredName != record.to.lastPathComponent {
      return try Self.wait { try await provider.rename(record.to, to: preferredName) }
    }
    return record.to
  }

  /// Longer than a server rename or move takes (a listing and a request,
  /// each with the client's own 30 s budget); past it the undo reports a timeout.
  static let waitBudget: DispatchTimeInterval = .seconds(120)

  /// Blocks the calling thread until the async work finishes. AppUndo runs
  /// the inversion on a GCD thread (never the cooperative pool, whose few
  /// threads the awaited work needs).
  private static func wait<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) throws
    -> T
  {
    let semaphore = DispatchSemaphore(value: 0)
    let box = ResultBox<T>()
    Task.detached(priority: .userInitiated) {
      do {
        box.set(.success(try await work()))
      } catch {
        box.set(.failure(error))
      }
      semaphore.signal()
    }
    guard semaphore.wait(timeout: .now() + waitBudget) == .success else {
      throw FileSystemError.timedOut(path: "")
    }
    return try box.get()
  }

  private final class ResultBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<T, Error>?
    func set(_ result: Result<T, Error>) {
      lock.lock()
      self.result = result
      lock.unlock()
    }
    func get() throws -> T {
      lock.lock()
      defer { lock.unlock() }
      guard let result else { throw FileSystemError.timedOut(path: "") }
      return try result.get()
    }
  }
}
