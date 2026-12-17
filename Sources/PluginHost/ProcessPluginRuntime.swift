import Foundation

/// Tier B: the plugin is a child process speaking JSON-RPC over stdin/stdout.
/// Unlike JS it can be killed: a timeout stops it; the next dispatch
/// relaunches lazily. stdout AND stderr are always drained (stderr → plugin log).
/// The child runs under `PluginSeatbelt`: it writes only to its data and
/// temporary folders and reaches the network only with `network.client`.
/// It is spawned as a `ProcessGroup`: stopping it stops what it started, and
/// a worker that ignores SIGTERM is killed after the grace.
public final class ProcessPluginRuntime: PluginRuntime, @unchecked Sendable {
  // @unchecked: every stored property below is touched only on `queue`.
  public let manifest: PluginManifest
  private let folderURL: URL
  private let services: HostServices
  private let queue: DispatchQueue
  private var worker: ProcessGroup?
  private var parser = RPCFrameParser()
  private var pending: [Int: CheckedContinuation<JSONValue?, Error>] = [:]
  /// Ids of in-flight `execute` requests: a toast is allowed only while one
  /// runs — column calls happen on every directory load, without the user.
  private var pendingCommandIDs: Set<Int> = []
  /// Ids of in-flight `columnValues` requests: an invalidation while one runs
  /// would be a loop (invalidate → fetch → invalidate …).
  private var pendingColumnIDs: Set<Int> = []
  private var nextID = 1
  /// Requests whose id is kept while they run (see the two sets above).
  private enum TrackedCall { case command, column }
  /// The runtime's own deadline, a little inside the catalog's: the runtime
  /// kills the worker and answers `.timeout` before the catalog gives up on
  /// the call.
  static let ownDeadlineShare = 0.9
  /// Bumped for every launch and on every forget: bytes still arriving from a
  /// worker that was given up on are dropped, so a stale worker can never
  /// answer the ids of its replacement.
  private var generation = 0
  /// The launch in progress, shared by every caller that finds no live worker,
  /// so two concurrent column calls cannot start two children.
  private var launchInProgress: Task<Void, Error>?
  private let initializeTimeout: TimeInterval
  /// Set when the live worker exited on its own (written on `queue`): a call
  /// that then finds no worker failed because of that crash, not because the
  /// host stopped the worker.
  private var lastCrash: PluginError?
  /// The child's writable folders live in `<root>/<id>`. Data sits next to
  /// the Plugins folder (`OcelotFM/PluginData`).
  private let dataRoot: URL
  private let temporaryRoot: URL
  private let sandboxLauncherPath: String
  /// Read from any thread (the catalog asks before dispatching); written on `queue`.
  private let readyLock = NSLock()
  private var handshakeDone = false
  public var isReady: Bool {
    readyLock.lock()
    defer { readyLock.unlock() }
    return handshakeDone
  }
  private func setReady(_ ready: Bool) {
    readyLock.lock()
    handshakeDone = ready
    readyLock.unlock()
  }
  /// A polite shutdown request gets this long before the child is terminated.
  private static let shutdownGrace: TimeInterval = 1

  public init(
    manifest: PluginManifest, folderURL: URL, services: HostServices,
    environment: RuntimeEnvironment = RuntimeEnvironment()
  ) {
    self.manifest = manifest
    self.folderURL = folderURL
    self.services = services
    self.dataRoot = environment.dataRoot(besidePluginFolder: folderURL)
    self.temporaryRoot = environment.temporaryRoot
    self.sandboxLauncherPath = environment.sandboxLauncherPath
    self.initializeTimeout = environment.initializeTimeout
    self.queue = DispatchQueue(label: "dev.ocelot.plugin.process.\(manifest.id)")
    Self.ignoreSIGPIPE
  }

  deinit {
    // Backstop only; `deactivate()` is the polite path.
    if let worker, worker.isRunning { worker.stop(grace: Self.shutdownGrace) }
  }

  /// Writing to a child whose read end is gone raises SIGPIPE, which KILLS the host
  /// process by default. Ignoring it turns the write into a thrown EPIPE error.
  private static let ignoreSIGPIPE: Void = { signal(SIGPIPE, SIG_IGN) }()

  public var restartsAfterTimeout: Bool { true }
  public var startupAllowance: TimeInterval { initializeTimeout }

  public var executableURL: URL { folderURL.appendingPathComponent(manifest.entry) }

  // MARK: PluginRuntime

  public func execute(_ command: CommandID, context: CommandContext) async throws {
    try await ensureRunning()
    let params = try JSONValue(
      encoding: RPCMethod.ExecuteParams(command: command.rawValue, context: context))
    _ = try await request(
      RPCMethod.execute, params, timeout: PluginCatalog.effectiveTimeout * Self.ownDeadlineShare,
      tracked: .command)
  }

  public func columnValues(_ column: ColumnID, paths: [String], context: CommandContext)
    async throws -> [String: ColumnValue]
  {
    try await ensureRunning()
    let params = try JSONValue(
      encoding: RPCMethod.ColumnValuesParams(
        column: column.rawValue, paths: paths, context: context))
    let result = try await request(
      RPCMethod.columnValues, params,
      timeout: PluginCatalog.effectiveColumnTimeout * Self.ownDeadlineShare,
      tracked: .column)
    guard let result, result != .null else { return [:] }
    guard case .object(let object) = result else {
      throw PluginError.scriptError("column provider must return an object {path: value}")
    }
    return object.mapValues { ColumnValue(wire: $0) }
  }

  /// Polite shutdown; stragglers are terminated after `shutdownGrace`.
  public func deactivate() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      queue.async {
        if let worker = self.worker, worker.isRunning {
          try? self.write(.notification(method: RPCMethod.shutdown, params: .null))
          DispatchQueue.global().asyncAfter(deadline: .now() + Self.shutdownGrace) {
            if worker.isRunning { worker.stop(grace: Self.shutdownGrace) }
          }
        }
        self.forgetWorker(failingPendingWith: RPCError.transportClosed)
        continuation.resume()
      }
    }
  }

  // MARK: Lifecycle

  private func ensureRunning() async throws {
    let launch: Task<Void, Error> = await withCheckedContinuation { continuation in
      queue.async { [self] in
        // Order matters: a launch in progress has a running process whose
        // handshake is not done yet — callers must join it, not skip ahead.
        if let inProgress = launchInProgress {
          continuation.resume(returning: inProgress)
          return
        }
        if worker?.isRunning == true, isReady {
          continuation.resume(returning: Task {})
          return
        }
        let task = Task { [self] in
          defer { self.queue.async { self.launchInProgress = nil } }
          try await self.launch()
        }
        launchInProgress = task
        continuation.resume(returning: task)
      }
    }
    try await launch.value
  }

  private func launch() async throws {
    let url = executableURL
    guard FileManager.default.isExecutableFile(atPath: url.path) else {
      throw PluginError.scriptError(
        "entry \(manifest.entry) is missing or not executable (chmod +x)")
    }
    // Every start runs only consented files, a relaunch after a crash or a
    // timeout too: the files may have been swapped while the worker was down.
    guard await services.confirmFiles() else { throw PluginError.filesChanged }
    let seatbelt = try makeSeatbelt()
    try await spawnWorker(entry: url, seatbelt: seatbelt)
    try await handshake()
    setReady(true)
  }

  /// Starts the child under the seatbelt and makes it the live worker.
  private func spawnWorker(entry url: URL, seatbelt: PluginSeatbelt) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      queue.async { [weak self] in
        guard let self else {
          continuation.resume(throwing: RPCError.transportClosed)
          return
        }
        let child: ProcessGroup
        do {
          child = try ProcessGroup.spawn(
            self.sandboxLauncherPath, arguments: seatbelt.arguments(entry: url.path),
            environment: ChildEnvironment.forPlugin(seatbelt), cwd: self.folderURL.path,
            standardInput: .pipe)
        } catch {
          continuation.resume(
            throwing: PluginError.scriptError("could not launch: \(error.localizedDescription)"))
          return
        }
        self.watch(child)
        self.worker = child
        self.lastCrash = nil
        continuation.resume()
      }
    }
  }

  /// Reads the child's stdout (frames) and stderr (the plugin's log) and
  /// notices when it exits. Runs on `queue`.
  private func watch(_ child: ProcessGroup) {
    parser = RPCFrameParser()
    generation += 1
    let generation = self.generation
    // Empty reads are ignored, never used to detach the handler: the exit
    // watcher removes both handlers once the child is gone.
    child.stdout.readabilityHandler = { [weak self] handle in
      let data = handle.availableData
      guard !data.isEmpty, let self else { return }
      self.queue.async { self.didRead(data, from: generation) }
    }
    child.stderr.readabilityHandler = { [weak self] handle in
      let data = handle.availableData
      guard !data.isEmpty, let self else { return }
      for line in String(decoding: data, as: UTF8.self).split(separator: "\n")
      where !line.isEmpty {
        self.services.log(self.manifest.id, "stderr", String(line))
      }
    }
    DispatchQueue.global().async { [weak self] in
      let status = child.wait()
      guard let self else { return }
      self.queue.async {
        child.stdout.readabilityHandler = nil
        child.stderr.readabilityHandler = nil
        self.services.log(self.manifest.id, "info", "process exited with status \(status)")
        // Still the live worker: nobody stopped it, so it died on its own.
        if self.worker === child {
          self.lastCrash = .crashed(status: status)
          self.forgetWorker(failingPendingWith: PluginError.crashed(status: status))
        }
      }
    }
  }

  /// `initialize` with the granted permissions. A child that fails it must
  /// not live on: the next call would launch another and this one would
  /// outlive Disable, unwatched.
  private func handshake() async throws {
    let grants = (manifest.parsedPermissions ?? []).map(\.wireString)
    let params = try JSONValue(
      encoding: RPCMethod.InitializeParams(
        hostAPIVersion: HostAPIVersion.current.description,
        grantedPermissions: grants))
    do {
      _ = try await request(RPCMethod.initialize, params, timeout: initializeTimeout)
    } catch {
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        queue.async {
          self.killWorker()
          continuation.resume()
        }
      }
      throw error
    }
  }

  /// Fails closed: without sandbox-exec the plugin does not run at all.
  private func makeSeatbelt() throws -> PluginSeatbelt {
    guard FileManager.default.isExecutableFile(atPath: sandboxLauncherPath) else {
      throw PluginError.scriptError(
        "\(sandboxLauncherPath) is unavailable; process plugins never run unconfined")
    }
    do {
      return try PluginSeatbelt(
        dataFolder: try PluginSeatbelt.makeFolder(for: manifest.id, in: dataRoot),
        temporaryFolder: try PluginSeatbelt.makeFolder(for: manifest.id, in: temporaryRoot),
        homeFolder: FileManager.default.homeDirectoryForCurrentUser,
        allowsNetwork: manifest.parsedPermissions?.contains(.networkClient) == true)
    } catch let error as PluginError {
      throw error
    } catch {
      throw PluginError.scriptError(
        "could not prepare the plugin's folders: \(error.localizedDescription)")
    }
  }

  // MARK: Requests

  /// Id-matched request with a deadline. Timeout → terminate() so the next
  /// dispatch relaunches; the continuation resumes exactly once (removal from
  /// `pending` on the queue is the gate).
  private func request(
    _ method: String, _ params: JSONValue, timeout: TimeInterval, tracked: TrackedCall? = nil
  ) async throws -> JSONValue? {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<JSONValue?, Error>) in
      queue.async { [weak self] in
        guard let self else {
          continuation.resume(throwing: RPCError.transportClosed)
          return
        }
        let id = self.nextID
        self.nextID += 1
        self.pending[id] = continuation
        switch tracked {
        case .command: self.pendingCommandIDs.insert(id)
        case .column: self.pendingColumnIDs.insert(id)
        case nil: break
        }
        do {
          try self.write(.request(id: id, method: method, params: params))
        } catch {
          self.pending[id] = nil
          self.pendingCommandIDs.remove(id)
          self.pendingColumnIDs.remove(id)
          continuation.resume(throwing: error)
          return
        }
        self.queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
          guard let self, let waiting = self.pending.removeValue(forKey: id) else { return }
          self.pendingCommandIDs.remove(id)
          self.pendingColumnIDs.remove(id)
          self.services.log(
            self.manifest.id, "error", "\(method) timed out after \(timeout) s — terminating")
          self.killWorker()
          // Only the call that hit its deadline is a timeout; the others lost their transport.
          waiting.resume(throwing: PluginError.timeout)
        }
      }
    }
  }

  /// Never write to a dead child: check `isRunning` and use the throwing write.
  private func write(_ message: RPCMessage) throws {
    guard let worker, worker.isRunning, let stdin = worker.stdin else {
      throw lastCrash ?? RPCError.transportClosed
    }
    try stdin.write(contentsOf: try RPCFraming.frame(message))
  }

  private func didRead(_ data: Data, from generation: Int) {
    guard generation == self.generation else { return }  // a worker already given up on
    for body in parser.append(data) {
      guard let message = try? RPCMessage.decode(body) else {
        services.log(manifest.id, "error", "malformed message from plugin")
        continue
      }
      switch message {
      case .response(let id, let result, let error):
        // late/unknown id → ignore
        guard let waiting = pending.removeValue(forKey: id) else { continue }
        pendingCommandIDs.remove(id)
        pendingColumnIDs.remove(id)
        if let error {
          waiting.resume(throwing: RPCError.remote(error))
        } else {
          waiting.resume(returning: result)
        }
      case .request(let id, let method, let params):
        handleIncoming(method, params)
        try? write(.response(id: id, result: .null, error: nil))
      case .notification(let method, let params):
        handleIncoming(method, params)
      }
    }
  }

  /// plugin → host during a request: notify / log only (PLUGINS.md §1).
  private func handleIncoming(_ method: String, _ params: JSONValue) {
    switch method {
    case RPCMethod.notify:
      guard !pendingCommandIDs.isEmpty else {
        services.log(
          manifest.id, "warning",
          "notify ignored: not during a command (columns are lookups, PLUGINS.md §6)")
        return
      }
      if let p = try? params.decode(RPCMethod.NotifyParams.self) {
        services.notify(
          PluginNotice(
            plugin: manifest.name, title: p.title, body: p.body,
            level: NoticeLevel(pluginText: p.level)))
      }
    case RPCMethod.log:
      if let p = try? params.decode(RPCMethod.LogParams.self) {
        services.log(manifest.id, p.level, p.message)
      }
    case RPCMethod.invalidateColumn:
      guard pendingColumnIDs.isEmpty else {
        services.log(
          manifest.id, "warning", "invalidateColumn ignored during a column call (it would loop)")
        return
      }
      guard let p = try? params.decode(RPCMethod.InvalidateColumnParams.self),
        manifest.columns.contains(where: { $0.id.rawValue == p.column }),
        (p.paths?.count ?? 0) <= PluginCatalog.columnBatchCap
      else {
        services.log(
          manifest.id, "warning",
          "invalidateColumn ignored: not a column of this plugin, or too many paths")
        return
      }
      services.invalidateColumn(manifest.id, p.column, p.paths)
    default:
      services.log(manifest.id, "warning", "unknown method from plugin: \(method)")
    }
  }

  /// Stop and forget the worker at once, so no later write targets its dead
  /// pipe while the exit watcher is still in flight. SIGTERM to the whole
  /// group, SIGKILL after the grace: a worker that traps TERM still goes.
  private func killWorker() {
    guard let worker else { return }
    forgetWorker(failingPendingWith: RPCError.transportClosed)
    if worker.isRunning { worker.stop(grace: Self.shutdownGrace) }
  }

  private func forgetWorker(failingPendingWith error: Error) {
    setReady(false)
    worker?.stdout.readabilityHandler = nil
    worker?.stderr.readabilityHandler = nil
    worker = nil
    generation += 1
    let waiting = pending
    pending.removeAll()
    pendingCommandIDs.removeAll()
    pendingColumnIDs.removeAll()
    for continuation in waiting.values { continuation.resume(throwing: error) }
  }
}
