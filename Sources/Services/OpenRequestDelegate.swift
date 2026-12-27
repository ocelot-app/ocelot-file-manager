import AppKit
import Foundation

/// Receives folders/files the system hands to Ocelot (default folder handler,
/// NSFileViewer "reveal" requests, `open -a Ocelot …`) and forwards them.
final class OpenRequestDelegate: NSObject, NSApplicationDelegate {
  @MainActor static var onOpen: (([URL]) -> Void)?
  /// `.ocelotplugin` packages (a double-click in Finder, `open -a`): they go
  /// to Install Plugin…, never into a window as folders.
  @MainActor static var onOpenPlugins: (([URL]) -> Void)?
  /// Opens Settings ▸ Plugins; installed by OcelotApp from its environment.
  @MainActor static var openPluginsSettings: (() -> Void)?
  /// Opens a browser window at Home; installed by OcelotApp from its environment.
  @MainActor static var openHomeWindow: (() -> Void)?

  /// Window restoration normally finishes well within this; the timer is the
  /// backstop for a launch where no restoration happens at all.
  private static let fallbackDelay: TimeInterval = 1.0
  private var restorationObserver: NSObjectProtocol?
  /// Kept alive here: AppKit holds the Services provider weakly.
  private let servicesProvider = ServicesProvider()
  private var fallbackDecided = false

  /// A file manager without a window is useless: when launch ends with no
  /// visible window (SwiftUI reopens none when every window was closed in the
  /// previous run), open one at Home. Decided once, on
  /// the restoration-finished notification or the backstop timer.
  func applicationDidFinishLaunching(_ notification: Notification) {
    DebugProbes.log("OcelotLaunch finished, windows=\(NSApp.windows.count)")
    NSApp.servicesProvider = servicesProvider
    NSUpdateDynamicServices()  // a rebuilt app's Services menu items are registered at once
    // `-OcelotOpenAtLaunch /folder` (DEBUG): what the system does when a folder is
    // handed over while the app is still starting ("Show in Finder", `open -a`).
    if let handed = DebugProbes.string("OcelotOpenAtLaunch") {
      application(NSApp, open: [URL(fileURLWithPath: handed, isDirectory: true)])
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
        let titles = NSApp.windows.filter { $0.isVisible && !($0 is NSPanel) }.map(\.title)
        DebugProbes.log("OcelotOpenAtLaunch windows=\(titles)")
      }
    }
    restorationObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didFinishRestoringWindowsNotification, object: nil, queue: .main
    ) { [weak self] _ in
      Task { @MainActor in self?.openHomeWindowIfNoneVisible(reason: "restoration finished") }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.fallbackDelay) { [weak self] in
      Task { @MainActor in self?.openHomeWindowIfNoneVisible(reason: "timer") }
    }
  }

  @MainActor
  private func openHomeWindowIfNoneVisible(reason: String) {
    guard !fallbackDecided else { return }
    fallbackDecided = true
    if let restorationObserver { NotificationCenter.default.removeObserver(restorationObserver) }
    let visible = NSApp.windows.filter { $0.isVisible && !($0 is NSPanel) }
    DebugProbes.log("OcelotLaunch \(reason): visible=\(visible.count) fallback=\(visible.isEmpty)")
    if visible.isEmpty { Self.openHomeWindow?() }
  }

  /// Only file URLs can be revealed; `open -a Ocelot https://…` is ignored.
  func application(_ application: NSApplication, open urls: [URL]) {
    let files = urls.filter(\.isFileURL)
    let packages = files.filter(PluginPackage.isPackage)
    let others = files.filter { !PluginPackage.isPackage($0) }
    Task { @MainActor in
      if !packages.isEmpty { Self.onOpenPlugins?(packages) }
      if !others.isEmpty { Self.onOpen?(others) }
    }
  }

  /// Dock icon click with no windows: SwiftUI handles reopening; nothing to do here.
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  { true }

  // MARK: Quit

  /// Work that must finish before the process exits (session, caches,
  /// plugin children). `willTerminateNotification` is too late for anything
  /// asynchronous: AppKit exits right after posting it, so a task queued
  /// there never runs. Installed by OcelotApp.
  @MainActor static var onTerminate: (() async -> Void)?
  /// A flush that hangs (a dead network volume under a database) must not
  /// keep the app from quitting; past this the exit goes ahead regardless.
  var terminationGrace: TimeInterval = 3
  /// `NSApp.reply(toApplicationShouldTerminate:)`; tests observe it instead.
  var replyToTermination: @MainActor (Bool) -> Void = {
    NSApp.reply(toApplicationShouldTerminate: $0)
  }

  /// Asked first: false keeps the app running (the user chose to look at
  /// what quitting would leave undone). Installed by OcelotApp.
  @MainActor static var confirmQuit: (() -> Bool)?
  /// The user chose to stay. By then AppKit has closed the sheets that were open.
  @MainActor static var onQuitCancelled: (() -> Void)?

  @MainActor
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if let confirm = Self.confirmQuit, !confirm() {
      Self.onQuitCancelled?()
      return .terminateCancel
    }
    guard let work = Self.onTerminate else { return .terminateNow }
    let replied = OneShotGate()
    let reply = replyToTermination
    let flush = Task { @MainActor in
      await work()
      if replied.claim() { reply(true) }
    }
    Task { @MainActor [grace = terminationGrace] in
      try? await Task.sleep(for: .seconds(grace))
      guard replied.claim() else { return }
      flush.cancel()
      NSLog("Quit: termination work did not finish within %.0f s; exiting anyway", grace)
      reply(true)
    }
    return .terminateLater
  }
}
