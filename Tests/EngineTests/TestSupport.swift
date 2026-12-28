import Foundation
import XCTest

/// Per-test sandbox under the user's temp dir. Nothing outside it is ever
/// touched: what a test trashes lands in `trash`, beside `root` so that a
/// listing or snapshot of the root never sees it.
final class Sandbox {
  private let base: URL
  let root: URL
  let trash: URL

  init() throws {
    base = FileManager.default.temporaryDirectory
      .appendingPathComponent("OcelotTests-\(UUID().uuidString)", isDirectory: true)
    root = base.appendingPathComponent("root", isDirectory: true)
    trash = base.appendingPathComponent(".Trash", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    FileOperations.trashLocation = .folder(trash)
  }

  func tearDown() {
    try? FileManager.default.removeItem(at: base)
  }

  @discardableResult
  func file(_ name: String, bytes: Int = 0, in dir: URL? = nil) throws -> URL {
    let url = (dir ?? root).appendingPathComponent(name)
    try Data(repeating: 0x41, count: bytes).write(to: url)
    return url
  }

  @discardableResult
  func dir(_ name: String, in parent: URL? = nil) throws -> URL {
    let url = (parent ?? root).appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

  /// Detects volume case mode by creating `a.txt` and probing `A.txt`.
  func isCaseInsensitive() throws -> Bool {
    let probe = try dir("case-probe-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: probe) }
    try file("a.txt", in: probe)
    return FileManager.default.fileExists(atPath: probe.appendingPathComponent("A.txt").path)
  }
}

func makeItem(
  _ name: String, isDirectory: Bool = false, isPackage: Bool = false, isHidden: Bool = false,
  size: Int64? = nil, modified: Date? = nil, kind: String? = nil,
  type: String? = nil, scheme: String = "file", url explicitURL: URL? = nil
) -> FileItem {
  let url: URL
  if let explicitURL {
    url = explicitURL
  } else if scheme == "file" {
    url = URL(fileURLWithPath: "/sandbox/\(name)", isDirectory: isDirectory)
  } else {
    url = URL(string: "\(scheme)://host/\(name)") ?? URL(fileURLWithPath: "/sandbox/\(name)")
  }
  return FileItem(
    url: url, name: name, isDirectory: isDirectory, isPackage: isPackage, isHidden: isHidden,
    size: size, modified: modified, contentTypeIdentifier: type,
    kindDescription: kind)
}

/// A list a `@Sendable` callback may append to from any thread.
final class LockedList<Element>: @unchecked Sendable {
  private let lock = NSLock()
  // Guarded by `lock`.
  private var storage: [Element] = []
  func append(_ element: Element) {
    lock.lock()
    storage.append(element)
    lock.unlock()
  }
  var items: [Element] {
    lock.lock()
    defer { lock.unlock() }
    return storage
  }
}

/// How long a test waits for a state that must come. A loaded machine (the
/// parallel test batch, a disk being indexed) holds back work at utility
/// priority and calls into system services for 10 s and more; a wait that is
/// too short then fails a different test each time. Waiting longer costs
/// nothing when it is quick.
let stateDeadline: Duration = .seconds(60)

/// Polls `condition` until it holds or `timeout` passes. Returns whether it held.
func waitUntil(_ timeout: Duration = stateDeadline, _ condition: @Sendable () -> Bool) async -> Bool
{
  let deadline = ContinuousClock.now + timeout
  while ContinuousClock.now < deadline {
    if condition() { return true }
    try? await Task.sleep(for: .milliseconds(20))
  }
  return condition()
}
