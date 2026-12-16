import AppKit
import Foundation
import XCTest

/// Per-test sandbox under the user's temp dir plus the app objects a pane needs.
/// Nothing outside the sandbox is touched: trashed items land in `trash`, the
/// settings live in a throw-away domain, the general pasteboard is never written.
@MainActor
final class PaneHarness {
  let root: URL
  /// Where `FileOperations.trash` puts items for this test, beside the cache
  /// database so it never shows up in a listing of `root`.
  let trash: URL
  /// Default apps live here, never in this Mac's Launch Services.
  let defaultApps = FakeDefaultApps()
  let undo: AppUndo
  let operations: OperationCenter
  let providers: ProviderRegistry
  /// Test-scoped archive provider: its own cache and a temp folder inside the sandbox.
  let archives: ArchiveProvider
  /// Folder sizes with a cache database inside the sandbox; panes made here get it.
  let sizes: FolderSizeService
  /// New ▸ Templates from a folder inside the sandbox, never the user's library.
  let templates: TemplateLibrary
  /// The cache database lives outside `root`, so it never shows up in a listing.
  let cacheDatabaseURL: URL
  private var panes: [PaneModel] = []
  /// A pasteboard of the harness's own: Cut, Copy and Paste never reach the user's.
  let clipboard = PasteboardService(
    pasteboard: NSPasteboard(name: NSPasteboard.Name("OcelotTests-\(UUID().uuidString)")))
  /// Folder views, made by `makeFolderViews`; panes made after that get them.
  private(set) var folderViews: FolderViewSettings?
  /// Beside the cache database, outside `root`.
  var folderViewDatabaseURL: URL {
    cacheDatabaseURL.deletingLastPathComponent().appendingPathComponent("OcelotFM.sqlite")
  }
  /// Settings that views read through `@AppStorage`, in a throw-away domain:
  /// parallel test processes share the standard one and would undo each
  /// other's settings. Hosted views get it with `.defaultAppStorage`. The
  /// domain is a file inside the sandbox: a named domain would leave a plist
  /// in ~/Library/Preferences for every run.
  let settings: UserDefaults
  private let settingsSuite: String

  init() throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("OcelotFeaturesTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    settingsSuite = root.appendingPathComponent("settings.plist").path
    guard let settings = UserDefaults(suiteName: settingsSuite) else {
      throw CocoaError(.fileWriteUnknown)
    }
    self.settings = settings
    // Models read and write the same domain the hosted views do.
    AppSettings.store = settings
    undo = AppUndo(operations: FileOperations(defaultApps: defaultApps))
    operations = OperationCenter(undo: undo)
    archives = ArchiveProvider(
      cache: ArchiveIndexCache(capacity: 4), passwords: ArchivePasswords(),
      materializer: ArchiveMaterializer(root: root.appendingPathComponent("materialized")))
    providers = ProviderRegistry([LocalFileSystemProvider(), archives])
    let beside = FileManager.default.temporaryDirectory
      .appendingPathComponent("OcelotFeaturesCache-\(UUID().uuidString)", isDirectory: true)
    cacheDatabaseURL = beside.appendingPathComponent("Cache.sqlite")
    trash = beside.appendingPathComponent(".Trash", isDirectory: true)
    FileOperations.trashLocation = .folder(trash)
    sizes = FolderSizeService(
      cache: FolderSizeCache(), store: try FolderSizeStore(fileURL: cacheDatabaseURL))
    sizes.timing = .fast
    templates = TemplateLibrary(folder: root.appendingPathComponent("Templates", isDirectory: true))
    sizes.onChange = { [weak self] paths in
      for pane in self?.panes ?? [] { pane.folderSizesDidChange(paths) }
    }
  }

  /// `name` zipped from `folder` with ditto (resource forks sequestered), next to the sandbox root.
  func zip(_ folder: URL, as name: String, password: String? = nil) throws -> URL {
    let url = root.appendingPathComponent(name)
    let process = Process()
    if let password {
      process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
      process.arguments = ["-q", "-r", "-P", password, url.path, "."]
      process.currentDirectoryURL = folder
    } else {
      process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
      process.arguments = ["-c", "-k", "--norsrc", folder.path, url.path]
    }
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
    return url
  }

  /// Folder views with their database and default inside the sandbox. A
  /// second call is a relaunch: a fresh object on the same database.
  @discardableResult
  func makeFolderViews() -> FolderViewSettings {
    folderViews?.retire()
    let views = FolderViewSettings(databaseURL: folderViewDatabaseURL, defaults: settings)
    views.panes = { [weak self] in self?.panes ?? [] }
    folderViews = views
    return views
  }

  /// Session storage in a throw-away defaults domain (a file in the sandbox), removed in `tearDown`.
  func makePersistence() throws -> PersistenceService {
    let name = root.appendingPathComponent("session-\(UUID().uuidString).plist").path
    sessionSuites.append(name)
    return PersistenceService(defaults: try XCTUnwrap(UserDefaults(suiteName: name)))
  }
  private var sessionSuites: [String] = []

  func tearDown() {
    clipboard.pasteboard.releaseGlobally()
    folderViews?.retire()
    templates.retire()
    for name in sessionSuites + [settingsSuite] {
      UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
    }
    try? FileManager.default.removeItem(at: root)
    try? FileManager.default.removeItem(at: cacheDatabaseURL.deletingLastPathComponent())
  }

  @discardableResult
  func file(_ name: String, in dir: URL? = nil, bytes: Int = 1) throws -> URL {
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

  /// A pane at `url`, with its first listing finished.
  func pane(at url: URL? = nil) async -> PaneModel {
    let pane = makePane(at: url ?? root)
    await pane.reloadAndWait()
    return pane
  }

  /// Every pane a test builds comes from here, so none keeps the app's shared
  /// sign-ins, templates or settings. `providers` replaces the harness's own.
  /// The double-click interval of every pane made here.
  static let slowClickInterval: TimeInterval = 0.05

  func makePane(at url: URL, providers: ProviderRegistry? = nil) -> PaneModel {
    let pane = PaneModel(
      providers: providers ?? self.providers, undo: undo, operations: operations, startURL: url)
    pane.templates = templates
    pane.networkSignIns = NetworkSignIns(credentials: InMemoryCredentialStore())
    pane.folderSizes = sizes
    pane.folderViews = folderViews
    // Never the user's setting; a test that needs the question turns it on.
    pane.asksBeforeTrash = { false }
    // Nor the user's double-click speed, which a test would then have to wait out.
    pane.slowClickInterval = { PaneHarness.slowClickInterval }
    pane.clipboard = clipboard
    panes.append(pane)
    return pane
  }
}

/// Polls `condition` until it holds or `timeout` passes. Returns whether it held.
/// The default is generous: tests run in parallel processes and a busy machine
/// slows every step; a passing test returns as soon as the condition holds.
@MainActor
func waitUntil(_ timeout: Duration = .seconds(10), _ condition: @MainActor () -> Bool) async -> Bool
{
  let deadline = ContinuousClock.now + timeout
  while ContinuousClock.now < deadline {
    if condition() { return true }
    try? await Task.sleep(for: .milliseconds(20))
  }
  return condition()
}

/// How long a test waits for a tag to be written. The write is a call into a
/// system service: 15 ms at rest, but 1–11 s under heavy load (clustered at
/// 10–11 s), so the default would race it. Waiting longer costs nothing when
/// it is quick.
let tagWriteDeadline: Duration = .seconds(60)

/// How long a test waits for a kqueue event to reach a model. Watchers
/// deliver on a utility-priority queue, which a loaded machine (the parallel
/// test batch) holds back past the default wait. Waiting longer costs
/// nothing when it is quick.
let watchEventDeadline: Duration = .seconds(60)

/// A kqueue watch starts delivering a moment after it is made, and a change
/// made before that is never reported. Files are added to `folder` until
/// `reached` holds, so no fixed pause decides whether the watch is live.
/// Returns whether it held within `watchEventDeadline`.
@MainActor
func armWatch(in folder: URL, until reached: @MainActor () -> Bool) async throws -> Bool {
  /// One file per wait: often enough to arm quickly, few enough files that
  /// every one of them is listed and watched without effort.
  let pause: Duration = .milliseconds(500)
  let deadline = ContinuousClock.now + watchEventDeadline
  var index = 0
  while !reached(), ContinuousClock.now < deadline {
    try Data().write(to: folder.appendingPathComponent("arming-\(index)"))
    index += 1
    _ = await waitUntil(pause) { reached() }
  }
  return reached()
}

/// A value a background reader (a `@Sendable` closure) sees while the test changes it.
final class Flag: @unchecked Sendable {
  private let lock = NSLock()
  // Guarded by `lock`.
  private var stored: Bool
  init(_ value: Bool) { stored = value }
  var value: Bool {
    get {
      lock.lock()
      defer { lock.unlock() }
      return stored
    }
    set {
      lock.lock()
      stored = newValue
      lock.unlock()
    }
  }
}

extension AppActions {
  /// A Pro context whose actions do nothing (tests that do not exercise Shortcuts).
  @MainActor static var inert: AppActions {
    AppActions(open: { _ in }, reveal: { _ in }, selection: { [] })
  }
}

/// Default-app settings in memory (Open With tests); can be told to refuse
/// like a user who says no to the system's confirmation.
final class FakeDefaultApps: DefaultAppStore, @unchecked Sendable {
  private let lock = NSLock()
  // Guarded by `lock`.
  private var apps: [String: URL] = [:]
  private var refusal: DefaultAppError?
  private var calls: [(String, URL)] = []

  func current(forType type: String) -> URL? {
    lock.lock()
    defer { lock.unlock() }
    return apps[type]
  }

  func set(_ app: URL, forType type: String) throws {
    lock.lock()
    defer { lock.unlock() }
    if let refusal { throw refusal }
    apps[type] = app
    calls.append((type, app))
  }

  func preset(_ app: URL, forType type: String) {
    lock.lock()
    apps[type] = app
    lock.unlock()
  }
  func refuse(with error: DefaultAppError?) {
    lock.lock()
    refusal = error
    lock.unlock()
  }
  var setCount: Int {
    lock.lock()
    defer { lock.unlock() }
    return calls.count
  }
}

/// A window far outside every display, hosting `view` and laid out once, for
/// tests that render real views. The caller keeps it and closes it.
@MainActor
func hostOffScreen(
  _ view: NSView, size: NSSize, styleMask: NSWindow.StyleMask = [.borderless]
) -> NSWindow {
  let window = NSWindow(
    contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size),
    styleMask: styleMask, backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.contentView = view
  window.orderBack(nil)
  window.contentView?.layoutSubtreeIfNeeded()
  return window
}
