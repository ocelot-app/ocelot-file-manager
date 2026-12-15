import Foundation

extension CommandID {
  static let about = CommandID("ocelot.app.about")
  static let whatsNew = CommandID("ocelot.app.whatsNew")
  static let checkForUpdates = CommandID("ocelot.app.checkForUpdates")
  static let welcome = CommandID("ocelot.app.welcome")
  static let serverChanges = CommandID("ocelot.app.serverChanges")
}

extension CommandRegistry {
  /// `openLink` goes to the default browser; tests pass their own.
  func registerAppMenu(
    windowOpener: WindowOpener,
    openLink: @escaping @MainActor (URL) -> Void = { WorkspaceService.open($0) }
  ) {
    registerAppAction(Self.menuBar(.about, "About Ocelot")) { AboutPanelService.show() }
    registerAppAction(Self.menuBar(.whatsNew, "What's New")) { windowOpener.openWhatsNew?() }
    registerAppAction(Self.menuBar(.welcome, "Welcome to Ocelot")) { windowOpener.openWelcome?() }
    registerAppAction(Self.menuBar(.serverChanges, "Changes to Upload")) {
      windowOpener.showServerChanges()
    }
    // A build that does not update itself sends the user to the releases page.
    registerAppAction(Self.menuBar(.checkForUpdates, "Check for Updates…")) {
      if let check = windowOpener.checkForUpdates {
        check()
        return
      }
      guard let page = AppIdentity.releasesURL else {
        NSLog("Check for Updates: the releases address is not a URL")
        return
      }
      openLink(page)
    }
  }
}
