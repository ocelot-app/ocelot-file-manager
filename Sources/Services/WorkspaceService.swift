import AppKit
import Foundation

/// Thin NSWorkspace adapter. The only place Features may reach the workspace from.
@MainActor
enum WorkspaceService {
  /// Opens a file or package with its default application. Failures are logged,
  /// never fatal — the user simply sees nothing happen.
  static func open(_ url: URL) {
    if !NSWorkspace.shared.open(url) {
      NSLog("WorkspaceService: could not open %@", url.path)
    }
  }

  struct Application: Identifiable, Hashable, Sendable {
    let url: URL
    let name: String
    var id: String { url.path }
  }

  /// Apps able to open `url`, default first, deduplicated by path. Computed lazily
  /// when the Open With submenu is built. Callable off the main actor (a file
  /// on a network volume makes Launch Services wait).
  nonisolated static func applications(toOpen url: URL) -> [Application] {
    let workspace = NSWorkspace.shared
    return ordered(
      defaultApp: workspace.urlForApplication(toOpen: url),
      candidates: workspace.urlsForApplications(toOpen: url)
    )
    .map { app in Application(url: app, name: displayName(of: app)) }
  }

  /// The app that opens `url` now (per-file choice, else the type's default).
  nonisolated static func currentApplication(for url: URL) -> URL? {
    NSWorkspace.shared.urlForApplication(toOpen: url)?.standardizedFileURL
  }

  /// Default first, each app once (by path), in the system's order otherwise.
  nonisolated static func ordered(defaultApp: URL?, candidates: [URL]) -> [URL] {
    var seen = Set<String>()
    return ([defaultApp].compactMap { $0 } + candidates)
      .map(\.standardizedFileURL)
      .filter { seen.insert($0.path).inserted }
  }

  nonisolated static func displayName(of app: URL) -> String {
    (FileManager.default.displayName(atPath: app.path) as NSString).deletingPathExtension
  }

  static func open(_ urls: [URL], with application: Application) {
    NSWorkspace.shared.open(
      urls, withApplicationAt: application.url,
      configuration: NSWorkspace.OpenConfiguration()
    ) { _, error in
      if let error { NSLog("WorkspaceService: open with failed: %@", error.localizedDescription) }
    }
  }

  /// A plugin's `app.open`: the app is looked up by bundle id
  /// and the folder opened on the main actor; false when it is not installed.
  nonisolated static func openFolder(_ folder: URL, inAppWithBundleID bundleID: String) -> Bool {
    guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
      return false
    }
    Task { @MainActor in open([folder], with: Application(url: app, name: displayName(of: app))) }
    return true
  }

  static func revealInFinder(_ urls: [URL]) {
    guard !urls.isEmpty else { return }
    NSWorkspace.shared.activateFileViewerSelecting(urls)
  }

  /// Privacy ▸ Full Disk Access pane. macOS offers NO API to request FDA; this is all an app can do.
  static func openFullDiskAccessSettings() {
    if let url = URL(
      string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
    {
      NSWorkspace.shared.open(url)
    }
  }

  /// Ejects a removable or network volume; throws when something still uses
  /// it. `nonisolated` on purpose: unmounting a dead share can wait for the
  /// server, so callers may run it from a detached task.
  /// Unmounting waits for the disk to flush (seconds for a slow USB stick):
  /// never on the main actor.
  nonisolated static func eject(_ volume: URL) async throws {
    try await Task.detached(priority: .userInitiated) {
      try NSWorkspace.shared.unmountAndEjectDevice(at: volume)
    }.value
  }

  /// "The volume is busy": something still holds files open on it.
  nonisolated static func isVolumeBusy(_ error: Error) -> Bool {
    let error = error as NSError
    let fBsyErr = -47
    return (error.domain == NSOSStatusErrorDomain && error.code == fBsyErr)
      || (error.domain == NSPOSIXErrorDomain && error.code == Int(EBUSY))
      || error.code == fBsyErr
  }

  /// The programs holding files open on the volume at `volume`, by name:
  /// what `lsof` reports for its mount point, without this app's own entry
  /// being hidden (it is named as the app). Blocking: run off the main actor.
  nonisolated static func programsUsing(_ volume: URL) -> [String] {
    guard
      let result = try? ToolRunner.run(
        "/usr/sbin/lsof", arguments: ["-F", "pc", volume.path], timeout: lsofTimeout,
        stdoutCap: lsofOutputCap),
      !result.timedOut
    else { return [] }
    return programNames(
      fromLsof: result.stdout, ownPID: ProcessInfo.processInfo.processIdentifier,
      ownName: AppIdentity.fullName)
  }

  /// A few seconds: the answer is a hint, and an eject error must not wait for it.
  nonisolated static let lsofTimeout: TimeInterval = 5
  /// Far more than the names of the programs that hold one disk.
  nonisolated static let lsofOutputCap = 4 * 1_024 * 1_024
  /// More names than this would not fit in a message.
  nonisolated static let maxProgramNames = 5

  /// Names from `lsof -F pc` output (`p<pid>` then `c<command>` per process),
  /// each once, in order of appearance, at most `maxProgramNames`.
  nonisolated static func programNames(fromLsof data: Data, ownPID: Int32, ownName: String)
    -> [String]
  {
    var names: [String] = []
    var pid: Int32?
    for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
      guard let tag = line.first else { continue }
      let value = String(line.dropFirst())
      if tag == "p" {
        pid = Int32(value)
      } else if tag == "c", !value.isEmpty {
        let name = pid == ownPID ? ownName : value
        if !names.contains(name) { names.append(name) }
      }
      if names.count == maxProgramNames { break }
    }
    return names
  }

  /// Privacy ▸ Automation pane: which apps may control which (AI assistants among them).
  static func openAutomationSettings() {
    let candidates = [
      "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation",
      "x-apple.systempreferences:com.apple.preference.security",
    ]
    for candidate in candidates {
      if let url = URL(string: candidate), NSWorkspace.shared.open(url) { return }
    }
  }

  /// Privacy ▸ Files and Folders pane, where TCC denials are reverted.
  static func openFilesAndFoldersSettings() {
    let candidates = [
      "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders",
      "x-apple.systempreferences:com.apple.preference.security",
    ]
    for candidate in candidates {
      if let url = URL(string: candidate), NSWorkspace.shared.open(url) { return }
    }
  }
}
