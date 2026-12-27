import Foundation

/// Runs a system tool with a deadline and bounded output. Synchronous and
/// blocking: callers run it off the main actor. The environment is minimal
/// and `LANG=C` so the output format never depends on the user's locale.
struct ToolRunner {
  struct Result {
    let status: Int32
    let stdout: Data
    let stderr: String
    let timedOut: Bool
  }

  static let defaultTimeout: TimeInterval = 60
  /// How often `shouldStop` is asked while the tool runs: a quarter second
  /// of writing is far less than any reserve it guards.
  static let watchInterval: TimeInterval = 0.25
  static let defaultStdoutCap = 64 * 1_024 * 1_024
  /// stderr is for messages; a tool that writes more is repeating itself.
  static let stderrCap = 64 * 1_024

  /// Collects stdout up to `stdoutCap` bytes (beyond it the child is terminated).
  static func run(
    _ executable: String, arguments: [String], timeout: TimeInterval = defaultTimeout,
    stdoutCap: Int = defaultStdoutCap, stopWhenStderrContains marker: String? = nil,
    environment: [String: String] = [:], shouldStop: () -> Bool = { false }
  ) throws -> Result {
    var collected = Data()
    let result = try run(
      executable, arguments: arguments, timeout: timeout, stopWhenStderrContains: marker,
      environment: environment, shouldStop: shouldStop
    ) { chunk in
      guard collected.count + chunk.count <= stdoutCap else { return false }
      collected.append(chunk)
      return true
    }
    return Result(
      status: result.status, stdout: collected, stderr: result.stderr, timedOut: result.timedOut)
  }

  /// Streams stdout to `sink`; a sink returning false stops the child (output
  /// limit reached). `marker` in stderr stops it too: a tool that asks for
  /// input it can never get (stdin is /dev/null) would otherwise ask again
  /// until the deadline. `shouldStop`, asked every `watchInterval`, stops
  /// it for a reason only the caller can see (a disk filling up).
  /// `environment` overrides entries of the minimal one.
  /// `sink` runs on the calling thread only and never outlives
  /// this call: a reader thread queues the chunks, this thread hands them on.
  /// (Handing `sink` to a pipe's readabilityHandler let Foundation keep it
  /// after `run` returned — a trap under `withoutActuallyEscaping`.)
  static func run(
    _ executable: String, arguments: [String], timeout: TimeInterval = defaultTimeout,
    stopWhenStderrContains marker: String? = nil, environment: [String: String] = [:],
    shouldStop: () -> Bool = { false }, sink: (Data) -> Bool
  ) throws -> Result {
    let (process, out, err) = makeProcess(
      executable, arguments: arguments, environment: environment)
    let finished = DispatchSemaphore(value: 0)
    let state = RunState()
    let chunks = ChunkQueue()
    process.terminationHandler = { _ in finished.signal() }
    try process.run()
    // Set after launch so the handler can stop the child by its pid (plain data
    // across threads); anything written before is still in the pipe.
    let pid = process.processIdentifier
    let markerBytes = marker.map { Data($0.utf8) }
    err.fileHandleForReading.readabilityHandler = { handle in
      let data = handle.availableData
      guard !data.isEmpty else { return }
      if state.appendStderr(data, watchingFor: markerBytes) { kill(pid, SIGTERM) }
    }
    startReading(out.fileHandleForReading, into: chunks)

    let deadline = DispatchTime.now() + timeout
    let timedOut = deliver(chunks, to: sink, until: deadline, shouldStop: shouldStop) {
      process.terminate()
    }
    chunks.abandon()
    if timedOut || finished.wait(timeout: deadline) == .timedOut {
      stop(process, finished: finished)
    }
    err.fileHandleForReading.readabilityHandler = nil
    // the child is done: nothing to stop
    _ = state.appendStderr(err.fileHandleForReading.readDataToEndOfFile(), watchingFor: nil)
    return Result(
      status: process.isRunning ? -1 : process.terminationStatus, stdout: Data(),
      stderr: String(decoding: state.stderr, as: UTF8.self), timedOut: timedOut || process.isRunning
    )
  }

  /// A fixed environment (the tool's own messages in English, for the
  /// stderr marker), no stdin, and pipes for both outputs.
  private static func makeProcess(
    _ executable: String, arguments: [String], environment: [String: String]
  ) -> (Process, out: Pipe, err: Pipe) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    let minimal = ["PATH": "/usr/bin:/bin", "LANG": "C", "LC_ALL": "C"]
    process.environment = minimal.merging(environment) { _, given in given }
    process.standardInput = FileHandle.nullDevice
    let out = Pipe()
    let err = Pipe()
    process.standardOutput = out
    process.standardError = err
    return (process, out, err)
  }

  /// A blocking read loop needs its own thread; it captures nothing but the pipe and the queue.
  private static func startReading(_ reader: FileHandle, into chunks: ChunkQueue) {
    Thread.detachNewThread {
      while true {
        // This thread has no pool of its own: without one every chunk would
        // stay in memory until the tool ends.
        let data = autoreleasepool { reader.availableData }
        if data.isEmpty {
          chunks.end()
          return
        }
        chunks.push(data)
      }
    }
  }

  /// Hands queued stdout to `sink` until the end of output; after the sink
  /// or `shouldStop` says stop, the rest is read and dropped. Returns true
  /// on timeout.
  private static func deliver(
    _ chunks: ChunkQueue, to sink: (Data) -> Bool, until deadline: DispatchTime,
    shouldStop: () -> Bool, stopChild: () -> Void
  ) -> Bool {
    var stopped = false
    func stop() {
      stopped = true
      stopChild()
    }
    var nextWatch = DispatchTime.now() + watchInterval
    while true {
      switch chunks.next(until: min(deadline, nextWatch)) {
      case .data(let data):
        if !stopped, !sink(data) { stop() }
        // Output that never ends must not outrun the time limit.
        if DispatchTime.now() >= deadline { return true }
      case .end:
        return false
      case .timedOut:
        if DispatchTime.now() >= deadline { return true }
      }
      // Asked on time even while output keeps coming.
      if DispatchTime.now() >= nextWatch {
        nextWatch = .now() + watchInterval
        if !stopped, shouldStop() { stop() }
      }
    }
  }

  /// The deadline passed: ask, then insist.
  private static func stop(_ process: Process, finished: DispatchSemaphore) {
    process.terminate()
    if finished.wait(timeout: .now() + 2) == .timedOut {
      kill(process.processIdentifier, SIGKILL)
      _ = finished.wait(timeout: .now() + 2)
    }
  }

  /// stdout chunks from the reader thread, in order, then one end marker.
  /// A full queue holds the reader, and with it the tool: a sink slower than
  /// the tool must not collect the whole output in memory.
  private final class ChunkQueue: @unchecked Sendable {
    enum Next {
      case data(Data)
      case end, timedOut
    }
    private let lock = NSLock()
    /// Counts what can be taken: every chunk plus the end marker.
    private let available = DispatchSemaphore(value: 0)
    /// Counts the free places. A pipe gives at most 64 KB at a time.
    private let room = DispatchSemaphore(value: 0)
    private static let capacity = 128
    // Guarded by `lock`. `next` returns `.end` only once `chunks` is empty.
    private var chunks: [Data] = []
    private var isAbandoned = false

    init() {
      // Signalled up from zero: a semaphore may not end below its first value.
      for _ in 0..<Self.capacity { room.signal() }
    }

    func push(_ data: Data) {
      room.wait()
      lock.lock()
      defer { lock.unlock() }
      if isAbandoned {
        room.signal()  // nobody makes room any more: the next push must not wait
      } else {
        chunks.append(data)
        available.signal()
      }
    }

    /// Nobody takes chunks any more; the reader drains the pipe to its end.
    func abandon() {
      lock.lock()
      defer { lock.unlock() }
      isAbandoned = true
      room.signal()
    }

    func end() { available.signal() }

    func next(until deadline: DispatchTime) -> Next {
      guard available.wait(timeout: deadline) == .success else { return .timedOut }
      lock.lock()
      defer { lock.unlock() }
      guard !chunks.isEmpty else { return .end }
      room.signal()
      return .data(chunks.removeFirst())
    }
  }

  /// stderr bytes are written from the pipe handler's thread.
  private final class RunState: @unchecked Sendable {
    private let lock = NSLock()
    // Guarded by `lock`: at most `stderrCap` bytes; `markerSeen` turns true once.
    private var stderrBytes = Data()
    private var markerSeen = false

    /// Keeps the first `stderrCap` bytes. True exactly once: the first time
    /// `marker` shows up (a marker split across two reads is found too).
    func appendStderr(_ data: Data, watchingFor marker: Data?) -> Bool {
      lock.lock()
      defer { lock.unlock() }
      stderrBytes.append(data.prefix(max(0, ToolRunner.stderrCap - stderrBytes.count)))
      guard let marker, !markerSeen else { return false }
      let window = stderrBytes.suffix(data.count + marker.count)
      markerSeen = window.range(of: marker) != nil || data.range(of: marker) != nil
      return markerSeen
    }

    var stderr: Data {
      lock.lock()
      defer { lock.unlock() }
      return stderrBytes
    }
  }
}
