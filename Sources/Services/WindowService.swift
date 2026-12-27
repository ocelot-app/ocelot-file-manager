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

  /// The file windows, noted as they open: a question the app asks by
  /// itself must not hang on Settings or a small window that closes itself.
  private static let fileWindows = NSHashTable<NSWindow>.weakObjects()

  static func noteFileWindow(_ window: NSWindow) { fileWindows.add(window) }

  /// The frontmost file window on the screen. Unlike the key and the main
  /// window, there is one while another app is in front too.
  static var frontFileWindow: NSWindow? {
    NSApplication.shared.orderedWindows.first { fileWindows.contains($0) && $0.isVisible }
  }

  static func activateApp() { NSApplication.shared.activate(ignoringOtherApps: true) }

  /// One bounce of the Dock icon while another app is in front; nothing otherwise.
  static func requestAttention() {
    NSApplication.shared.requestUserAttention(.informationalRequest)
  }
}
