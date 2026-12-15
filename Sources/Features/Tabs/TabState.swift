import Foundation
import Observation
import SwiftUI

/// One tab: its panes and which one is active. The core shows one pane; a
/// module (`PaneArrangement`) may add panes and show them together.
@MainActor
@Observable
final class TabState: Identifiable {
  let id = UUID()
  private(set) var panes: [PaneModel]
  private(set) var activePaneID: UUID
  /// The module's name for how the tab shows its panes; saved with the
  /// session. The core never reads it.
  var arrangementName = ""
  private let makePane: WindowState.PaneFactory
  private var isLive = true

  init(pane: PaneModel, makePane: @escaping WindowState.PaneFactory) {
    panes = [pane]
    activePaneID = pane.id
    self.makePane = makePane
  }

  /// Make `pane` the command target (clicked or keyboard-focused).
  func activate(_ pane: PaneModel) {
    guard panes.contains(where: { $0.id == pane.id }), pane.id != activePaneID else { return }
    activePaneID = pane.id
    pane.networkRefresher.attentionChanged()  // the newly active folder is checked often
  }

  /// A new pane at `url` after the others, live when the tab is.
  @discardableResult
  func appendPane(at url: URL) -> PaneModel {
    let pane = makePane(url)
    pane.window = activePane.window
    pane.setLive(isLive)
    panes.append(pane)
    return pane
  }

  /// The panes from `index` on stop for good (they drop their watchers);
  /// focus goes to the first pane when the active one was among them.
  func removePanes(from index: Int) {
    for pane in detachPanes(from: index) { pane.retire() }
  }

  /// The panes from `index` on leave the tab still running (to become tabs of
  /// their own); the first pane always stays.
  func detachPanes(from index: Int) -> [PaneModel] {
    guard index >= 1, index < panes.count else { return [] }
    let detached = Array(panes[index...])
    panes.removeLast(panes.count - index)
    if !panes.contains(where: { $0.id == activePaneID }) { activePaneID = panes[0].id }
    return detached
  }

  var activePane: PaneModel {
    panes.first { $0.id == activePaneID } ?? panes[0]
  }

  var title: String { activePane.title }
  var url: URL { activePane.currentURL }

  /// Background tabs drop their watchers (fd budget) and reload on activation.
  func setLive(_ live: Bool) {
    isLive = live
    for pane in panes { pane.setLive(live) }
  }

  func contains(_ pane: PaneModel) -> Bool {
    panes.contains { $0 === pane }
  }

  /// The tab is gone for good: every pane stops its work.
  func retire() {
    for pane in panes { pane.retire() }
  }
}
