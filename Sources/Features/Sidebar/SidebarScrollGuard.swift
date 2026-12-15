import AppKit
import SwiftUI

/// Pins the sidebar List to a zero horizontal scroll offset. A List's
/// NSScrollView that scrolls sideways while its column is briefly narrower
/// than the rows (a toolbar item appearing and going) never clamps back, and
/// the content stays shifted. A sidebar has nothing to scroll sideways, so the
/// guard disables the horizontal scroller and resets any sideways offset.
/// Attach it to any row content; it finds the enclosing scroll view itself.
struct SidebarScrollGuard: NSViewRepresentable {
  func makeNSView(context: Context) -> GuardView { GuardView() }
  func updateNSView(_ view: GuardView, context: Context) {}

  final class GuardView: NSView {
    private var observer: NSObjectProtocol?

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      detach()
      guard window != nil, let scroll = enclosingScrollView else { return }
      scroll.hasHorizontalScroller = false
      scroll.horizontalScrollElasticity = .none
      let clip = scroll.contentView
      clip.postsBoundsChangedNotifications = true
      observer = NotificationCenter.default.addObserver(
        forName: NSView.boundsDidChangeNotification, object: clip,
        queue: .main
      ) { [weak clip] _ in
        guard let clip, clip.bounds.origin.x != 0 else { return }
        clip.setBoundsOrigin(NSPoint(x: 0, y: clip.bounds.origin.y))
      }
      if clip.bounds.origin.x != 0 { clip.setBoundsOrigin(NSPoint(x: 0, y: clip.bounds.origin.y)) }
    }

    private func detach() {
      if let observer { NotificationCenter.default.removeObserver(observer) }
      observer = nil
    }

    deinit { detach() }
  }
}
