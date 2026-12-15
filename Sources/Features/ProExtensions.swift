import SwiftUI

/// Where the closed Pro module plugs into the core's views (open core). A build without the
/// module leaves every slot nil, and the views simply show nothing there.
/// Pro feature code never lives behind a flag in the core — only in the module.
@MainActor
@Observable
final class ProExtensions {
  /// Properties ▸ Sharing & Permissions: editing ACL entries, + − and
  /// ⋯ ▸ Apply to Enclosed Items (Pro). Without it the ACL rows are read-only.
  var sharingTools: (any SharingPermissionsTools)?
  /// Shows a tab that has more than one pane. Without it a tab shows one pane
  /// and a session saved with more opens each extra pane as a tab of its own.
  var paneArrangement: (any PaneArrangement)?
  /// A strip along the bottom of every window.
  var windowAccessory: (any WindowAccessory)?
  /// Lists of paths the module keeps with the session; set by the app before
  /// the module installs.
  var storage: (any ModuleListStorage)?
  /// The edition's update feed: a build with the module must never take the
  /// release without it, which would remove the module.
  var updateChannel = "open"
  /// Run after files changed through Ocelot (an operation finished, an undo).
  @ObservationIgnored private(set) var fileChangeObservers: [() -> Void] = []

  func observeFileChanges(_ observer: @escaping () -> Void) {
    fileChangeObservers.append(observer)
  }

  func filesDidChange() {
    for observer in fileChangeObservers { observer() }
  }
}

/// Arranges the panes of a tab with more than one (the module's layouts).
@MainActor
protocol PaneArrangement {
  /// The panes area of `tab`.
  func content(for tab: TabState) -> AnyView
  /// A restored tab got its saved panes and arrangement name: make them agree.
  func restored(_ tab: TabState)
}

/// A strip along the bottom of every window, below the panes.
@MainActor
protocol WindowAccessory {
  /// The strip for `window`, or nil while it is hidden there.
  func view(for window: WindowState, pane: PaneModel) -> AnyView?
}

/// Lists of paths a module keeps with the session, by the module's key
/// (`AppSaveState.moduleLists`). The core reads none of them.
@MainActor
protocol ModuleListStorage: AnyObject {
  func moduleList(_ key: String) -> [BookmarkedPath]
  /// Keeps the list and saves the session.
  func setModuleList(_ list: [BookmarkedPath], for key: String)
}

/// What the Pro module adds to the Sharing & Permissions table. Edits go into
/// the draft like every other edit: nothing is written before Apply.
@MainActor
protocol SharingPermissionsTools {
  /// Changes ACL entry `index` of the draft to `level` (No Access removes it: an entry that grants nothing has no reason to exist).
  func setLevel(_ level: AccessLevel, ofEntry index: Int, in context: SharingToolsContext)
  /// The controls left of Reset / Apply.
  func controls(_ context: SharingToolsContext) -> AnyView
}

/// Everything the Pro tools may read or edit for one item.
@MainActor
struct SharingToolsContext {
  let pane: PaneModel
  let permissions: FilePermissions
  let draft: PermissionsDraft
  let selectedRow: SharingRow?
  let clearSelection: () -> Void
  let isEditable: Bool
}
