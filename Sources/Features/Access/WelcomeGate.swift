import Foundation

/// Decides whether the welcome window opens by itself: at every launch that
/// finds no Full Disk Access, until the user ticks "Don't show this again".
/// Help ▸ Welcome to Ocelot opens it at any time without asking the gate.
@MainActor
final class WelcomeGate {
  private let access: DiskAccessMonitor
  private let isHidden: () -> Bool
  /// Every browser window asks when it appears; only the first ask counts.
  private var asked = false
  /// Help asked with no window open: the next window shows it whatever else holds.
  private var pending = false

  init(access: DiskAccessMonitor, isHidden: @escaping () -> Bool = { AppSettings.welcomeHidden }) {
    self.access = access
    self.isHidden = isHidden
  }

  /// Help ▸ Welcome to Ocelot with every window closed: the window it opens shows the sheet.
  func showOnNextWindow() { pending = true }

  /// Shows the sheet through `open` when it is due.
  func showIfDue(open: () -> Void) async {
    if pending {
      pending = false
      open()
      return
    }
    guard !asked, !isHidden() else { return }
    asked = true
    var granted = access.hasFullDiskAccess
    if granted == nil { granted = await access.refresh() }
    if granted == false { open() }
  }
}
