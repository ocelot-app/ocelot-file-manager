import AppKit
import SwiftUI

/// Hands over the NSWindow a SwiftUI window's content lives in, once it is
/// attached: SwiftUI has no API to close one particular window (AppleScript's
/// `close`), AppKit does.
struct HostWindowReader: NSViewRepresentable {
  let onWindow: (NSWindow) -> Void

  func makeNSView(context: Context) -> NSView { ReaderView(onWindow: onWindow) }
  func updateNSView(_ nsView: NSView, context: Context) {}

  private final class ReaderView: NSView {
    let onWindow: (NSWindow) -> Void

    init(onWindow: @escaping (NSWindow) -> Void) {
      self.onWindow = onWindow
      super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if let window { onWindow(window) }
    }
  }
}

/// Tells whether a window can be seen at all (not hidden with the app, not
/// minimized, not fully covered): AppKit's occlusion state, from the start
/// and on every change.
@MainActor
enum OcclusionObserver {
  static func observe(_ window: NSWindow, onChange: @escaping @MainActor (_ visible: Bool) -> Void)
    -> NSObjectProtocol
  {
    onChange(window.occlusionState.contains(.visible))
    return NotificationCenter.default.addObserver(
      forName: NSWindow.didChangeOcclusionStateNotification, object: window,
      queue: .main
    ) { [weak window] _ in
      guard let window else { return }
      let visible = window.occlusionState.contains(.visible)
      MainActor.assumeIsolated { onChange(visible) }
    }
  }
}
