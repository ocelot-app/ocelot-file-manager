import AppKit
import SwiftUI

/// An invisible view that watches this window's events of `mask` through a
/// local monitor while it is in a window. It never hit-tests, so it can sit
/// behind or over other views; `handler` gets the event and the view (for
/// coordinates) and returns the event to pass on, or nil to consume it.
struct LocalEventMonitor: NSViewRepresentable {
  let mask: NSEvent.EventTypeMask
  let handler: (NSEvent, NSView) -> NSEvent?

  func makeNSView(context: Context) -> MonitorView {
    let view = MonitorView()
    view.mask = mask
    view.handler = handler
    return view
  }

  func updateNSView(_ view: MonitorView, context: Context) { view.handler = handler }

  final class MonitorView: NSView {
    var mask: NSEvent.EventTypeMask = []
    var handler: ((NSEvent, NSView) -> NSEvent?)?
    private var monitor: Any?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      removeMonitor()
      guard window != nil else { return }
      monitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
        guard let self, let window = self.window, event.window === window,
          let handler = self.handler
        else { return event }
        return handler(event, self)
      }
    }

    private func removeMonitor() {
      if let monitor { NSEvent.removeMonitor(monitor) }
      monitor = nil
    }

    deinit { removeMonitor() }
  }
}
