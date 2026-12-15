import Foundation

/// A tool run on a tier-A plugin's behalf (`ocelot.spawn`, PLUGINS.md §4):
/// resolved against a fixed list of folders, then run under the plugin's
/// Seatbelt profile through `sandbox-exec`, so a shell, an interpreter or
/// `find -exec` can only do what the plugin itself may do. Output is read in
/// chunks and capped; the tool is stopped when it floods or overruns its time.
///
/// Launched with `posix_spawn` rather than `Process`: the child becomes the
/// leader of its own process group, so stopping it stops everything it
/// started (`sh -c 'a | b'`), and only the three standard descriptors are
/// inherited — none of Ocelot's open files, sockets or databases.
enum SandboxedTool {
  /// Where tools come from, system folders first, so a tool planted in a
  /// user-writable folder never shadows `/usr/bin`. Nothing from `$PATH`.
  static let searchDirectories = [
    "/usr/bin", "/bin", "/usr/sbin", "/sbin", "/usr/local/bin", "/opt/homebrew/bin",
  ]
  /// Bytes of stdout (and of stderr) handed back at most; beyond it the tool is stopped.
  static let maxOutput = 1_000_000
  /// Pipes are read in slices this size, so a flood never lands in memory whole.
  static let readSlice = 64 * 1_024
  /// Shorter than the catalog's command budget, so a slow tool yields an error
  /// the plugin can report instead of the whole plugin being paused. Inside a
  /// column provider the bridge passes a share of the column's shorter budget.
  static let timeout: TimeInterval = 8
  /// After SIGTERM a tool that ignores it is killed for good.
  static let killGrace: TimeInterval = 2
  /// How often a reader checks whether the tool was given up on (milliseconds):
  /// a descendant that left the process group (`setsid`) can hold the pipe open
  /// after everything of ours is dead, and a plain read would wait forever.
  static let pollInterval: Int32 = 250

  /// What a plugin gets back: the JS object `{status, stdout, stderr?, truncated?, error?}`.
  struct Result {
    /// The exit status, or the signal number when the tool was stopped by one.
    var status: Int32 = -1
    var stdout = ""
    var stderr = ""
    var truncated = false
    var error: String?

    static func failure(_ reason: String) -> Result { Result(error: reason) }

    var jsObject: [String: Any] {
      var object: [String: Any] = ["status": Int(status), "stdout": stdout]
      if !stderr.isEmpty { object["stderr"] = stderr }
      if truncated { object["truncated"] = true }
      if let error { object["error"] = error }
      return object
    }
  }

  /// The executable for `tool`, or nil when no search folder has one.
  static func resolve(_ tool: String) -> URL? {
    guard Permission.isValidToolName(tool) else { return nil }
    for directory in searchDirectories {
      let candidate = URL(fileURLWithPath: directory).appendingPathComponent(tool)
      if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
    }
    return nil
  }

  /// Runs `executable` confined; blocking (the plugin's queue), never the main actor.
  static func run(
    _ executable: URL, arguments: [String], cwd: String?, seatbelt: PluginSeatbelt,
    launcherPath: String, timeout: TimeInterval = timeout
  ) -> Result {
    guard FileManager.default.isExecutableFile(atPath: launcherPath) else {
      return .failure("\(launcherPath) is unavailable; tools never run unconfined")
    }
    let child: ProcessGroup
    do {
      child = try ProcessGroup.spawn(
        launcherPath, arguments: seatbelt.arguments(entry: executable.path, arguments: arguments),
        environment: ChildEnvironment.forPlugin(seatbelt), cwd: cwd)
    } catch {
      return .failure(error.localizedDescription)
    }
    let timedOut = OneShotGate()
    let deadline = DispatchWorkItem {
      _ = timedOut.claim()
      child.stop(grace: killGrace)
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)

    let errDrained = DispatchGroup()
    var stderr = Capped()
    DispatchQueue.global().async(group: errDrained) {
      stderr = drain(child.stderr, of: child) { child.stop(grace: killGrace) }
    }
    let stdout = drain(child.stdout, of: child) { child.stop(grace: killGrace) }
    errDrained.wait()
    let status = child.wait()
    deadline.cancel()

    var result = Result(
      status: status, stdout: stdout.text, stderr: stderr.text,
      truncated: stdout.overflowed || stderr.overflowed)
    if result.truncated {
      result.error = "output exceeded \(maxOutput) bytes; the tool was stopped"
    } else if timedOut.isClaimed {
      result.error = "timed out after \(formatted(timeout)) s; the tool was stopped"
    }
    return result
  }

  private static func formatted(_ seconds: TimeInterval) -> String {
    seconds == seconds.rounded() ? String(Int(seconds)) : String(format: "%.1f", seconds)
  }

  private struct Capped {
    var data = Data()
    var overflowed = false
    var text: String { String(decoding: data, as: UTF8.self) }
  }

  /// Reads to EOF in slices, keeping `maxOutput` bytes. Past the cap the rest
  /// is discarded (the pipe must drain or the tool blocks) and `onOverflow`
  /// stops the tool. Once the tool has been given up on, a pipe that stays
  /// open (held by a descendant outside the group) is left behind.
  private static func drain(_ handle: FileHandle, of child: ProcessGroup, onOverflow: () -> Void)
    -> Capped
  {
    var capped = Capped()
    var buffer = [UInt8](repeating: 0, count: readSlice)
    let descriptor = handle.fileDescriptor
    while true {
      var request = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
      let ready = poll(&request, 1, pollInterval)
      if ready < 0 {
        if errno == EINTR { continue }
        return capped
      }
      if ready == 0 {
        if child.isAbandoned { return capped }
        continue
      }
      let count = read(descriptor, &buffer, buffer.count)
      if count < 0 {
        if errno == EINTR { continue }
        return capped
      }
      if count == 0 { return capped }  // EOF
      if capped.overflowed { continue }
      if capped.data.count + count > maxOutput {
        capped.data.append(contentsOf: buffer[0..<(maxOutput - capped.data.count)])
        capped.overflowed = true
        onOverflow()
      } else {
        capped.data.append(contentsOf: buffer[0..<count])
      }
    }
  }
}

/// A child process that leads its own process group: `stop` reaches every
/// descendant that did not call `setsid`, which `Process.terminate()` cannot.
final class ProcessGroup {
  enum StandardInput {
    /// `/dev/null`: a tool reads nothing from the host.
    case null
    /// A pipe the host writes to (`stdin` below): the JSON-RPC worker.
    case pipe
  }

  let pid: pid_t
  let stdout: FileHandle
  let stderr: FileHandle
  /// The write end of the child's stdin; nil when it reads `/dev/null`.
  let stdin: FileHandle?
  private let lock = NSLock()
  // Guarded by `lock`: once reaped, the pid (and so the group id) may be reused
  // by an unrelated process — a late kill must never reach it.
  private var reaped = false
  // Guarded by `lock`: SIGKILL went out; nothing of ours is expected to live on.
  private var abandoned = false

  private init(pid: pid_t, stdout: FileHandle, stderr: FileHandle, stdin: FileHandle?) {
    self.pid = pid
    self.stdout = stdout
    self.stderr = stderr
    self.stdin = stdin
  }

  /// The child leads a new process group (so `stop` reaches its children
  /// too), starts with default signal handling and no blocked signals, and
  /// inherits no descriptor but the three it is given.
  private static func configureNewGroup(_ attributes: inout posix_spawnattr_t?) {
    // Signal dispositions and the mask are inherited across exec: a host that
    // ignores SIGTERM would hand that on, and `stop` would then only ever kill.
    var allSignals = sigset_t()
    sigfillset(&allSignals)
    posix_spawnattr_setsigdefault(&attributes, &allSignals)
    var noSignals = sigset_t()
    sigemptyset(&noSignals)
    posix_spawnattr_setsigmask(&attributes, &noSignals)
    posix_spawnattr_setflags(
      &attributes,
      Int16(
        POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT
          | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
    posix_spawnattr_setpgroup(&attributes, 0)  // 0 = a new group led by the child
  }

  /// `posix_spawn` with its own process group, stdout and stderr piped, stdin
  /// as asked, every other descriptor closed (`POSIX_SPAWN_CLOEXEC_DEFAULT`).
  static func spawn(
    _ executable: String, arguments: [String], environment: [String: String], cwd: String?,
    standardInput: StandardInput = .null
  ) throws -> ProcessGroup {
    var out: [Int32] = [-1, -1]
    var err: [Int32] = [-1, -1]
    var input: [Int32] = [-1, -1]
    // Each failure closes what was opened before it: descriptors are a budget.
    guard pipe(&out) == 0 else { throw POSIXError(.EMFILE) }
    guard pipe(&err) == 0 else {
      closeBoth(out)
      throw POSIXError(.EMFILE)
    }
    if standardInput == .pipe, pipe(&input) != 0 {
      closeBoth(out)
      closeBoth(err)
      throw POSIXError(.EMFILE)
    }
    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    if standardInput == .pipe {
      posix_spawn_file_actions_adddup2(&actions, input[0], STDIN_FILENO)
    } else {
      posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
    }
    posix_spawn_file_actions_adddup2(&actions, out[1], STDOUT_FILENO)
    posix_spawn_file_actions_adddup2(&actions, err[1], STDERR_FILENO)
    // The un-suffixed addchdir exists from macOS 26 only; the _np one is fine at the 14.4 target.
    if let cwd { posix_spawn_file_actions_addchdir_np(&actions, cwd) }
    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    configureNewGroup(&attributes)

    let argv = ([executable] + arguments).map { strdup($0) } + [nil]
    let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer {
      for pointer in argv { free(pointer) }
      for pointer in envp { free(pointer) }
    }
    var pid: pid_t = 0
    let status = posix_spawn(&pid, executable, &actions, &attributes, argv, envp)
    close(out[1])
    close(err[1])
    if standardInput == .pipe { close(input[0]) }
    guard status == 0 else {
      close(out[0])
      close(err[0])
      if standardInput == .pipe { close(input[1]) }
      throw POSIXError(POSIXErrorCode(rawValue: status) ?? .EIO)
    }
    return ProcessGroup(
      pid: pid, stdout: FileHandle(fileDescriptor: out[0], closeOnDealloc: true),
      stderr: FileHandle(fileDescriptor: err[0], closeOnDealloc: true),
      stdin: standardInput == .pipe
        ? FileHandle(fileDescriptor: input[1], closeOnDealloc: true) : nil)
  }

  private static func closeBoth(_ ends: [Int32]) {
    for end in ends where end >= 0 { close(end) }
  }

  /// False once the child has been reaped by `wait()`.
  var isRunning: Bool {
    lock.lock()
    defer { lock.unlock() }
    return !reaped
  }

  /// True after the SIGKILL of `stop`: whatever still holds a pipe is not ours to wait for.
  var isAbandoned: Bool {
    lock.lock()
    defer { lock.unlock() }
    return abandoned
  }

  /// SIGTERM to the whole group now, SIGKILL after `grace` to whatever ignored it.
  func stop(grace: TimeInterval) {
    signalGroup(SIGTERM)
    DispatchQueue.global().asyncAfter(deadline: .now() + grace) { [self] in
      signalGroup(SIGKILL)
      lock.lock()
      abandoned = true
      lock.unlock()
    }
  }

  private func signalGroup(_ signal: Int32) {
    lock.lock()
    defer { lock.unlock() }
    guard !reaped else { return }
    kill(-pid, signal)
  }

  /// Blocks until the child exits; its exit status, or the signal that ended it.
  func wait() -> Int32 {
    var status: Int32 = 0
    while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
    lock.lock()
    reaped = true
    lock.unlock()
    if (status & 0x7f) == 0 { return (status >> 8) & 0xff }  // WIFEXITED → WEXITSTATUS
    return status & 0x7f  // WTERMSIG
  }
}
