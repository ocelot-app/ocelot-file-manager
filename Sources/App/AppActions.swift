import Foundation

/// What callers outside the window may ask of the running app: the Shortcuts
/// actions, the Services menu and the files the system hands over (the Dock,
/// AppleScript). One set, so they all act the same way.
@MainActor
struct AppActions {
  /// Folders open as tabs, files show selected in their folder ("Open in Ocelot").
  let open: ([URL]) -> Void
  /// Every item shows selected in its folder ("Reveal in Ocelot").
  let reveal: ([URL]) -> Void
  /// The frontmost pane's selection; empty without a window.
  let selection: () -> [URL]
}
