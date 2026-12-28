import Foundation
import XCTest

/// Sandboxed plugin folder + recording host services.
final class PluginSandbox {
  let root: URL
  let pluginsDir: URL
  /// Where runtimes built here give plugins their temporary folders: inside the
  /// sandbox, so a worker's files never reach the user's temp folder.
  let temporaryRoot: URL
  /// Signs the consents of every catalog made here, as the Keychain key does
  /// in the app: a relaunched catalog trusts what the first one stored.
  let consentKey = ConsentKeySource.fixed(Data((0..<32).map { _ in UInt8.random(in: 0...255) }))

  init() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "OcelotPluginTests-\(UUID().uuidString)", isDirectory: true)
    pluginsDir = root.appendingPathComponent("Plugins", isDirectory: true)
    temporaryRoot = root.appendingPathComponent("tmp", isDirectory: true)
    try FileManager.default.createDirectory(at: pluginsDir, withIntermediateDirectories: true)
  }

  func tearDown() { try? FileManager.default.removeItem(at: root) }

  @discardableResult
  func install(_ folder: String, manifest: String, script: String) throws -> URL {
    let dir = pluginsDir.appendingPathComponent(folder, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try manifest.write(
      to: dir.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
    try script.write(to: dir.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)
    return dir
  }

  func file(_ name: String, _ contents: String) throws -> URL {
    let url = root.appendingPathComponent(name)
    try contents.write(to: url, atomically: true, encoding: .utf8)
    return url
  }
}

final class Recorder: @unchecked Sendable {
  /// What the services were asked to do. Plugin queues append while the test
  /// reads, so every access goes through `lock`.
  private struct Calls {
    var notices: [String] = []
    var noticeLevels: [NoticeLevel] = []
    var noticePlugins: [String] = []
    var urls: [URL] = []
    var logs: [String] = []
    var opens: [(String, String)] = []
    var invalidations: [(String, String, [String]?)] = []
  }

  private let lock = NSLock()
  // Guarded by `lock`.
  private var calls = Calls()

  private func locked<T>(_ body: (inout Calls) -> T) -> T {
    lock.lock()
    defer { lock.unlock() }
    return body(&calls)
  }

  var notices: [String] { locked { $0.notices } }
  /// The level of each notice, in the same order.
  var noticeLevels: [NoticeLevel] { locked { $0.noticeLevels } }
  /// The plugin name each notice carried, in the same order.
  var noticePlugins: [String] { locked { $0.noticePlugins } }
  var urls: [URL] { locked { $0.urls } }
  var logs: [String] { locked { $0.logs } }
  /// `(bundle id, folder path)` of every `openInApp`; the fake "installs" every app.
  var opens: [(String, String)] { locked { $0.opens } }
  /// `(plugin, column, paths)` of every `invalidateColumn` that reached the services.
  var invalidations: [(String, String, [String]?)] { locked { $0.invalidations } }

  var services: HostServices {
    HostServices(
      notify: { [self] notice in
        locked {
          $0.notices.append("\(notice.title): \(notice.body)")
          $0.noticeLevels.append(notice.level)
          $0.noticePlugins.append(notice.plugin)
        }
      },
      openURL: { [self] url in locked { $0.urls.append(url) } },
      log: { [self] id, level, message in
        locked { $0.logs.append("[\(id)] \(level): \(message)") }
      },
      openInApp: { [self] bundleID, folder in
        locked { $0.opens.append((bundleID, folder.path)) }
        return true
      },
      invalidateColumn: { [self] plugin, column, paths in
        locked { $0.invalidations.append((plugin, column, paths)) }
      },
      // A runtime made without a catalog has no consent to check against.
      confirmFiles: { true })
  }
}

/// The id the host dispatches by: `plugin:<plugin>/<command>` (PLUGINS.md §5).
func qualified(_ command: String, plugin: String = "dev.test.plugin") -> CommandID {
  PluginCatalog.qualifiedCommandID(plugin: plugin, command: CommandID(command))
}

func manifestJSON(
  id: String = "dev.test.plugin", permissions: [String] = [], hostMin: String = "0.9",
  hostMax: String = "1",
  runtime: String = "javascript", commands: String = #"[{"id":"t.run","title":"Run"}]"#
) -> String {
  """
  { "id": "\(id)", "name": "Test", "version": "0.1", "runtime": "\(runtime)",
    "hostAPI": { "min": "\(hostMin)", "max": "\(hostMax)" },
    "permissions": [\(permissions.map { "\"\($0)\"" }.joined(separator: ","))], "commands": \(commands), "entry": "main.js" }
  """
}

let testContext = CommandContext(selectionPaths: [], directoryPath: "/tmp", paneID: "pane")

/// A POSIX sh tier-B plugin: answers every request with {ok:true}; `execute`
/// also emits stderr chatter and a "Fixture: hello" notify, after running
/// `onExecute` (which sees the request as `$body` and may call `notify <text>`);
/// `exitAfterExecute` makes it quit after the first execute so relaunch can be tested.
func rpcResponderScript(onExecute: String = "", exitAfterExecute: Bool = false) -> String {
  #"""
  #!/bin/sh
  send() { printf 'Content-Length: %d\r\n\r\n%s' "$(printf '%s' "$1" | wc -c | tr -d ' ')" "$1"; }
  notify() { send "{\"method\":\"notify\",\"params\":{\"title\":\"Fixture\",\"body\":\"$1\"}}"; }
  while :; do
    IFS= read -r header || exit 0
    len=$(printf '%s' "$header" | tr -d '\r' | sed -n 's/^Content-Length: *//p')
    [ -z "$len" ] && continue
    IFS= read -r blank
    body=$(dd bs=1 count="$len" 2>/dev/null)
    id=$(printf '%s' "$body" | sed -n 's/.*"id":\([0-9][0-9]*\).*/\1/p')
    method=$(printf '%s' "$body" | sed -n 's/.*"method":"\([a-zA-Z]*\)".*/\1/p')
    case "$method" in
      execute)
        echo "stderr chatter" 1>&2
        \#(onExecute)
        notify hello
        ;;
      shutdown) exit 0 ;;
    esac
    send "{\"id\":$id,\"result\":{\"ok\":true}}"
    \#(exitAfterExecute ? #"[ "$method" = "execute" ] && exit 0"# : "")
  done
  """#
}

/// How long a test waits for a state that must come. A loaded machine (the
/// parallel test batch, a disk being indexed) holds back work at utility
/// priority and calls into system services for 10 s and more; a wait that is
/// too short then fails a different test each time. Waiting longer costs
/// nothing when it is quick.
let stateDeadline: Duration = .seconds(60)

/// Polls `condition` every 20 ms until it holds or `timeout` passes (never a fixed sleep:
/// other test processes stretch every delay). On the main actor, as the
/// catalog and the tests are: a function without an actor runs its body on a
/// background thread, and a plain closure called from there reads main-actor
/// state while the main actor changes it.
@MainActor
func waitUntil(_ timeout: Duration = stateDeadline, _ condition: @MainActor () -> Bool) async
  -> Bool
{
  let deadline = ContinuousClock.now + timeout
  while ContinuousClock.now < deadline {
    if condition() { return true }
    try? await Task.sleep(for: .milliseconds(20))
  }
  return condition()
}

/// `waitUntil` for state behind an actor (a column cache count).
@MainActor
func waitUntilAsync(
  _ timeout: Duration = stateDeadline, _ condition: @MainActor () async -> Bool
) async -> Bool {
  let deadline = ContinuousClock.now + timeout
  while ContinuousClock.now < deadline {
    if await condition() { return true }
    try? await Task.sleep(for: .milliseconds(20))
  }
  return await condition()
}

/// Pids of processes whose command line matches `pattern` (`pgrep -f`); tags
/// in the pattern keep other test processes and the user's own out.
func processes(matching pattern: String) -> [String] {
  let pgrep = Process()
  pgrep.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
  pgrep.arguments = ["-f", pattern]
  let pipe = Pipe()
  pgrep.standardOutput = pipe
  do { try pgrep.run() } catch { return [] }
  pgrep.waitUntilExit()
  return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(
    separator: "\n"
  ).map(String.init)
}
