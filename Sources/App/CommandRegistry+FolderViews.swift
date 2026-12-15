import Foundation

extension CommandID {
  static let resetFolderView = CommandID("ocelot.view.resetFolder")
  static let applyViewToAllFolders = CommandID("ocelot.view.applyToAllFolders")
}

extension CommandRegistry {
  /// Every folder keeps its own view; these two make it the default or drop it.
  func registerFolderViewCommands() {
    register(
      Self.menuBar(.resetFolderView, "Reset This Folder to Default"),
      enabled: { $0.canResetFolderView }, execute: { _, pane in pane.resetFolderView() })
    // Asks first (PaneView): every folder's own view is forgotten.
    register(
      Self.menuBar(.applyViewToAllFolders, "Apply to All Folders…"),
      enabled: { $0.canApplyViewToAllFolders },
      execute: { _, pane in pane.confirmingApplyToAllFolders = true })
  }
}
