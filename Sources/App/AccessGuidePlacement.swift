import AppKit

/// Where the Full Disk Access guide sits: above every app's ordinary windows
/// (the user works in System Settings meanwhile, and the guide must stay in
/// sight) at the top right of the screen, clear of System Settings, which
/// opens near the middle.
@MainActor
enum AccessGuidePlacement {
  /// Room between the guide and the screen's edges.
  private static let margin: CGFloat = 24

  static func float(_ window: NSWindow) {
    window.level = .floating
    window.hidesOnDeactivate = false
    // The guide belongs to one visit to System Settings: macOS's "Quit &
    // Reopen" after the grant must not bring it back.
    window.isRestorable = false
    guard let visible = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
    let origin = NSPoint(
      x: visible.maxX - window.frame.width - margin,
      y: visible.maxY - window.frame.height - margin)
    window.setFrameOrigin(origin)
  }
}
