import CommonCrypto
import Foundation

/// The updater's two requests: the feed into memory, the archive into a file.
/// Both are plain GETs that say nothing about the user (no cookies, no cache,
/// no language list), are counted as they arrive and stop at their limit.
public struct UpdateTransport: Sendable {
  /// A server that stops answering must not leave a check waiting forever.
  static let requestTimeout: TimeInterval = 30

  /// Who signed this copy: a Team ID, or `unsignedTeam`. The same for every
  /// copy of one build, so it tells the site which build asks, not who.
  public static let teamHeader = "X-Ocelot-Team"
  public static let unsignedTeam = "none"
  /// The site's answer to a copy it does not publish for (a build signed by
  /// someone else): this header with `notOfficialMarker`, on an error status.
  /// The marker, not the status, decides: a firewall may answer 403 as well.
  static let refusalHeader = "X-Ocelot-Update"
  static let notOfficialMarker = "not-official"

  private let userAgent: String
  private let policy: UpdateURLPolicy
  private let configuration: @Sendable () -> URLSessionConfiguration

  /// `userAgent` and the headers a call adds are all a request tells about
  /// its sender.
  public init(
    userAgent: String, policy: UpdateURLPolicy,
    configuration: @escaping @Sendable () -> URLSessionConfiguration = { .ephemeral }
  ) {
    self.userAgent = userAgent
    self.policy = policy
    self.configuration = configuration
  }

  /// The body, at most `limit` bytes of it. `headers` go with the request
  /// and with every redirect on the way.
  public func data(from url: URL, limit: Int, headers: [String: String] = [:]) async throws
    -> Data
  {
    let receiver = Receiver(policy: policy, sink: .memory(limit: limit))
    try await run(url, receiver, headers: headers)
    return receiver.collected
  }

  /// Writes the body to `file` and returns its SHA-256 as lowercase hex. A
  /// body of any size but `size` fails; `progress` gets the bytes so far.
  public func download(
    from url: URL, to file: URL, size: Int64, progress: @escaping @Sendable (Int64) -> Void
  ) async throws -> String {
    guard FileManager.default.createFile(atPath: file.path, contents: nil) else {
      throw UpdateError.installFailed(file.lastPathComponent)
    }
    let handle = try FileHandle(forWritingTo: file)
    defer { try? handle.close() }
    let receiver = Receiver(
      policy: policy, sink: .file(handle, size: size), progress: progress)
    do {
      try await run(url, receiver)
    } catch {
      try? FileManager.default.removeItem(at: file)
      throw error
    }
    guard receiver.received == size else {
      try? FileManager.default.removeItem(at: file)
      throw UpdateError.archiveSizeMismatch
    }
    return receiver.digest()
  }

  private func run(_ url: URL, _ receiver: Receiver, headers: [String: String] = [:])
    async throws
  {
    guard policy.allows(url) else { throw UpdateError.addressNotAllowed }
    let session = URLSession(
      configuration: privateConfiguration(), delegate: receiver, delegateQueue: receiver.queue)
    // The session keeps its delegate until it is invalidated.
    defer { session.finishTasksAndInvalidate() }
    var request = URLRequest(url: url)
    for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
    let task = session.dataTask(with: request)
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        receiver.start(task, continuation)
      }
    } onCancel: {
      task.cancel()
    }
  }

  private func privateConfiguration() -> URLSessionConfiguration {
    let configuration = configuration()
    configuration.httpCookieAcceptPolicy = .never
    configuration.httpShouldSetCookies = false
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.timeoutIntervalForRequest = Self.requestTimeout
    // Without the second header the system would send the user's language list.
    configuration.httpAdditionalHeaders = ["User-Agent": userAgent, "Accept-Language": "en"]
    return configuration
  }
}

/// Receives one response. Everything but `start` runs on `queue`, which is
/// serial: the mutable state below is only touched there, and read by the
/// caller after the continuation resumed, when no callback is left.
private final class Receiver: NSObject, URLSessionDataDelegate {
  enum Sink {
    case memory(limit: Int)
    case file(FileHandle, size: Int64)
  }

  let queue: OperationQueue
  private let policy: UpdateURLPolicy
  private let sink: Sink
  private let progress: (@Sendable (Int64) -> Void)?
  private let limit: Int64
  private var continuation: CheckedContinuation<Void, Error>?
  /// How the request ended, kept when it ended before anyone waited for it
  /// (a task cancelled before it was resumed).
  private var outcome: Result<Void, Error>?
  /// The first reason to stop; the task is cancelled and this is what the caller gets.
  private var failure: UpdateError?
  private var checksum = CC_SHA256_CTX()
  private(set) var collected = Data()
  private(set) var received: Int64 = 0

  init(policy: UpdateURLPolicy, sink: Sink, progress: (@Sendable (Int64) -> Void)? = nil) {
    self.policy = policy
    self.sink = sink
    self.progress = progress
    switch sink {
    case .memory(let limit): self.limit = Int64(limit)
    case .file(_, let size): self.limit = size
    }
    queue = OperationQueue()
    queue.maxConcurrentOperationCount = 1
    super.init()
    CC_SHA256_Init(&checksum)
  }

  func start(_ task: URLSessionTask, _ continuation: CheckedContinuation<Void, Error>) {
    queue.addOperation {
      if let outcome = self.outcome {
        continuation.resume(with: outcome)
        return
      }
      self.continuation = continuation
      task.resume()
    }
  }

  func digest() -> String {
    var bytes = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
    CC_SHA256_Final(&bytes, &checksum)
    return bytes.map { String(format: "%02x", $0) }.joined()
  }

  private func stop(_ task: URLSessionTask, because reason: UpdateError) {
    if failure == nil { failure = reason }
    task.cancel()
  }

  private var tooLarge: UpdateError {
    switch sink {
    case .memory: return .feedTooLarge
    case .file: return .archiveSizeMismatch
    }
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    guard let url = request.url, policy.allows(url) else {
      stop(task, because: .addressNotAllowed)
      completionHandler(nil)
      return
    }
    completionHandler(request)
  }

  func urlSession(
    _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
  ) {
    // A file read (trying an update from a folder) has no status to check.
    if let http = response as? HTTPURLResponse, http.statusCode != 200 {
      let refusal = http.value(forHTTPHeaderField: UpdateTransport.refusalHeader)
      let isNotOfficial = refusal == UpdateTransport.notOfficialMarker
      stop(dataTask, because: isNotOfficial ? .notOfficialBuild : .badStatus(http.statusCode))
      completionHandler(.cancel)
      return
    }
    if response.expectedContentLength > limit {
      stop(dataTask, because: tooLarge)
      completionHandler(.cancel)
      return
    }
    completionHandler(.allow)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    guard failure == nil else { return }
    received += Int64(data.count)
    guard received <= limit else {
      stop(dataTask, because: tooLarge)
      return
    }
    switch sink {
    case .memory:
      collected.append(data)
    case .file(let handle, _):
      do {
        try handle.write(contentsOf: data)
      } catch {
        stop(dataTask, because: .installFailed(error.localizedDescription))
        return
      }
      data.withUnsafeBytes { _ = CC_SHA256_Update(&checksum, $0.baseAddress, CC_LONG($0.count)) }
    }
    progress?(received)
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    let outcome: Result<Void, Error>
    if let failure {
      outcome = .failure(failure)
    } else if let error = error as? URLError, error.code == .cancelled {
      outcome = .failure(CancellationError())
    } else if let error {
      outcome = .failure(UpdateError.network(error.localizedDescription))
    } else {
      outcome = .success(())
    }
    self.outcome = outcome
    continuation?.resume(with: outcome)
    continuation = nil
  }
}
