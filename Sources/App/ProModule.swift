import Foundation

/// Entry point of the closed Pro module (open core). The
/// module registers through the same seams plugins and built-ins use —
/// `CommandRegistry`, `ProExtensions` — and the core runs without it.
@MainActor
protocol ProModule {
  func install(into extensions: ProExtensions, registry: CommandRegistry, app: AppActions)
}

/// What actions from outside the window may ask of the running app: the
/// Shortcuts actions (every edition) and the Pro module.
@MainActor
struct AppActions {
  /// Folders open as tabs, files show selected in their folder ("Open in Ocelot").
  let open: ([URL]) -> Void
  /// Every item shows selected in its folder ("Reveal in Ocelot").
  let reveal: ([URL]) -> Void
  /// The frontmost pane's selection; empty without a window.
  let selection: () -> [URL]
}
