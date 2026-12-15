import Foundation
import SwiftUI

/// View modes and the icon size (grid zoom).
extension PaneModel {
  // MARK: View mode & zoom

  /// The user picked a view mode: this folder keeps it.
  func setViewMode(_ mode: ViewMode) {
    guard mode != viewMode else { return }
    switchView(to: mode, iconSide: mode.isGrid ? mode.defaultIconSide : iconSide)
    folderViewDidChange()
  }

  /// Switches the view without remembering it (a folder's stored view being applied).
  func switchView(to mode: ViewMode, iconSide side: CGFloat) {
    if mode != viewMode {
      abandonRename()  // the old view's name field goes away with it
      viewMode = mode
      if mode != .list { folderSizes?.cancel(owner: id) }  // only the list shows sizes
    }
    iconSide = min(ViewMode.maxIconSide, max(ViewMode.minIconSide, side))
  }

  /// `steps` > 0 zooms in. Clamped to ViewMode bounds; only meaningful in grid modes.
  func zoom(by steps: Int) {
    let next = iconSide + CGFloat(steps) * ViewMode.zoomStep
    iconSide = min(ViewMode.maxIconSide, max(ViewMode.minIconSide, next))
    folderViewDidChange()
  }

  func resetZoom() {
    iconSide = viewMode.defaultIconSide
    folderViewDidChange()
  }
}
