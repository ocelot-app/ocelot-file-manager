import AppKit

/// Window-level AppKit actions that SwiftUI exposes awkwardly or not at all.
@MainActor
enum WindowService {
  /// Closing the last tab closes the window (Cmd+W), as in tabbed Mac apps.
  static func closeKeyWindow() {
    NSApplication.shared.keyWindow?.performClose(nil)
  }

  /// Closes every window (teardown probes; the app keeps running).
  static func closeAllWindows() {
    for window in NSApplication.shared.windows { window.close() }
  }

  static func activateApp() { NSApplication.shared.activate(ignoringOtherApps: true) }

  /// One bounce of the Dock icon while another app is in front; nothing otherwise.
  static func requestAttention() {
    NSApplication.shared.requestUserAttention(.informationalRequest)
  }
}
