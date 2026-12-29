import Foundation
import Observation
import SwiftUI

/// Per-window state: tabs, the active tab, sidebar visibility.
@MainActor
@Observable
final class WindowState {
  typealias PaneFactory = @MainActor (URL) -> PaneModel

  /// Scripts refer to the window by this; a window a script asked for takes
  /// the request's id, so the script can be answered once it opens.
  let id: UUID
  /// Closes the window this state lives in (set by the window's root view).
  @ObservationIgnored var closeHostWindow: (() -> Void)?
  /// Brings the window this state lives in to the front (AppleScript's `activate`).
  @ObservationIgnored var focusHostWindow: (() -> Void)?
  private(set) var tabs: [TabState] = []
  private(set) var activeTabID: UUID
  var sidebarVisibility: NavigationSplitViewVisibility = .all
  var inspectorPresented = false {
    didSet { if !inspectorPresented { propertiesFollowPane() } }
  }
  /// The sidebar row Properties shows instead of the pane's selection, until
  /// the user chooses something in the pane.
  var inspectedRow: TreeSubject? {
    didSet { if inspectedRow?.item.id != oldValue?.item.id { watchInspectedRow() } }
  }
  /// Tells when another app renames, removes or changes that row's item.
  @ObservationIgnored var inspectedRowWatcher: DirectoryPathWatcher?
  @ObservationIgnored var inspectedRowCheck: Task<Void, Never>?
  /// Non-blocking notices above the tabs ("Couldn't restore …"), dismissible.
  private(set) var notices = WindowNotices()
  var connectSheetPresented = false
  /// The welcome sheet about Full Disk Access (`WelcomeGate`, Help ▸ Welcome to Ocelot).
  var welcomePresented = false
  /// This window's sidebar model.
  weak var sidebar: SidebarModel?
  /// Shows tabs with more than one pane (the module's); without it, a
  /// restored tab's extra panes become tabs of their own.
  @ObservationIgnored var paneArrangement: (any PaneArrangement)?
  /// Hidden, minimized or fully covered (set by the window's root view):
  /// folders on network volumes are not checked while nobody can see them.
  @ObservationIgnored private(set) var isOccluded = false
  /// A sheet or a question covers the window (SheetObserver).
  var isUnderSheet = false
  /// Keeps the host window's sheet observers alive with the window.
  @ObservationIgnored var sheetObservers: [NSObjectProtocol] = []
  /// Keeps the host window's occlusion observer alive with the window.
  @ObservationIgnored var occlusionObserver: NSObjectProtocol?

  /// What the toolbar shows, read from the active pane. A toolbar item that
  /// re-renders costs AppKit a rebuild of the item, and a tab switch touches
  /// what every item reads while changing the look of few: so items read
  /// these values, which change only when the look does.
  @ObservationIgnored private let derivedValues = DerivedValues<WindowState>()

  func derived<Value: Equatable>(
    _ key: String, _ compute: @escaping @MainActor (WindowState) -> Value
  ) -> Value {
    derivedValue(key, compute).value
  }

  func derivedValue<Value: Equatable>(
    _ key: String, _ compute: @escaping @MainActor (WindowState) -> Value
  ) -> DerivedValue<WindowState, Value> {
    derivedValues.value(key, of: self, compute)
  }

  /// The key window: its active pane's network folder is checked often.
  @ObservationIgnored private(set) var isKey = false

  func setKey(_ key: Bool) {
    guard key != isKey else { return }
    isKey = key
    activePane.networkRefresher.attentionChanged()
  }

  /// Back on screen: network folders re-list once (checks were paused meanwhile).
  func setOccluded(_ occluded: Bool) {
    guard occluded != isOccluded else { return }
    isOccluded = occluded
    guard !occluded else { return }
    for pane in activeTab.panes where pane.isLive && pane.isNetworkVolume {
      pane.load(silent: true)
    }
  }

  // MARK: Notices

  func post(_ text: String, level: NoticeLevel) { notices.post(text, level: level) }

  func post(_ notice: PluginNotice) { notices.post(notice) }

  func postRenamedDownloads(_ items: [RenamedItem]) { notices.postRenamedDownloads(items) }

  /// How long a notice about a made item stays: long enough to read it and
  /// reach for Show. Tests pass a short one.
  @ObservationIgnored var madeNoticeDuration: Duration = .seconds(10)

  /// Says what was made and where. It leaves by itself: nothing went wrong,
  /// and nobody has to answer it.
  func post(made record: CreatedRecord) {
    notices.post(made: record)
    Task { [weak self, madeNoticeDuration] in
      try? await Task.sleep(for: madeNoticeDuration)
      self?.notices.removeMade { $0 == record }
    }
  }

  /// Items `isGone` picks are not there any more: nothing is left to show.
  func dropMadeNotices(where isGone: (URL) -> Bool) {
    notices.removeMade { isGone($0.url) }
  }

  /// Show: the made item, selected in its folder, in the active pane. Another
  /// item that took its name is not it; then only the folder opens.
  func showMade(_ record: CreatedRecord) {
    notices.removeMade { $0 == record }
    let pane = activePane
    Task {
      let isThere = await Task.detached(priority: .userInitiated) {
        record.fingerprint?.stillSameEntry(at: record.url) ?? false
      }.value
      if isThere {
        pane.reveal(record.url)
      } else {
        pane.navigate(to: record.url.deletingLastPathComponent())
      }
    }
  }

  func dismissNotice(_ level: NoticeLevel) { notices.dismiss(level) }

  // MARK: Session

  func snapshot() -> WindowSnapshot {
    WindowSnapshot(
      tabs: tabs.map { tab in
        TabSnapshot(
          panes: tab.panes.map {
            PaneSnapshot(path: $0.sessionPath, viewMode: $0.viewMode.rawValue)
          },
          layout: tab.arrangementName,
          activePaneIndex: tab.panes.firstIndex { $0.id == tab.activePaneID } ?? 0)
      },
      activeTabIndex: activeIndex)
  }

  /// Replaces the window's INITIAL tab with the restored ones (paths already
  /// validated by the caller). Tabs opened meanwhile — a folder handed over at
  /// launch, a quick ⌘T — are kept after them and the newest stays active:
  /// restoring runs asynchronously and must not discard what the user asked for.
  func replaceTabs(with snapshots: [TabSnapshot], resolvedPaths: [[URL]], activeTabIndex: Int) {
    guard !snapshots.isEmpty else { return }
    let initial = tabs.filter { $0.id == initialTabID }
    let openedMeanwhile = tabs.filter { $0.id != initialTabID }
    var restored: [TabState] = []
    var savedActive: TabState?
    for (index, snapshot) in snapshots.enumerated() {
      guard let tab = restoredTab(snapshot, urls: resolvedPaths[index]) else { continue }
      if index == activeTabIndex { savedActive = tab }
      restored.append(tab)
      restored += tabsForExtraPanes(of: tab)
    }
    guard let lastRestored = restored.last else { return }
    for tab in initial { tab.retire() }
    for tab in openedMeanwhile { tab.setLive(false) }
    tabs = restored + openedMeanwhile
    let active = openedMeanwhile.last ?? savedActive ?? lastRestored
    activeTabID = active.id
    active.setLive(true)
  }

  /// One saved tab with its panes at their folders (the view mode comes with
  /// each folder's own view, not with the session).
  private func restoredTab(_ snapshot: TabSnapshot, urls: [URL]) -> TabState? {
    guard let first = urls.first else { return nil }
    let tab = TabState(pane: makePane(first), makePane: makePane)
    adopt(tab)
    tab.setLive(false)
    for url in urls.dropFirst() { tab.appendPane(at: url) }
    tab.arrangementName = snapshot.layout
    if snapshot.activePaneIndex < tab.panes.count {
      tab.activate(tab.panes[snapshot.activePaneIndex])
    }
    paneArrangement?.restored(tab)
    return tab
  }

  /// Without an arrangement a tab shows one pane: every other saved pane
  /// opens as a tab of its own, so no folder of the session is lost.
  private func tabsForExtraPanes(of tab: TabState) -> [TabState] {
    guard paneArrangement == nil else { return [] }
    tab.arrangementName = ""
    return tab.detachPanes(from: 1).map { pane in
      let own = TabState(pane: pane, makePane: makePane)
      own.setLive(false)
      return own
    }
  }

  func toggleInspector() { inspectorPresented.toggle() }

  private let makePane: PaneFactory
  /// The tab the window opened with; session restore replaces exactly this one.
  private let initialTabID: UUID

  init(id: UUID = UUID(), startURL: URL, makePane: @escaping PaneFactory) {
    DebugProbes.log("OcelotWindow created at \(startURL.path)")
    self.id = id
    self.makePane = makePane
    let first = TabState(pane: makePane(startURL), makePane: makePane)
    tabs = [first]
    activeTabID = first.id
    initialTabID = first.id
    adopt(first)
  }

  var activeTab: TabState {
    tabs.first { $0.id == activeTabID } ?? tabs[0]
  }

  var activePane: PaneModel { activeTab.activePane }

  var activeIndex: Int { tabs.firstIndex { $0.id == activeTabID } ?? 0 }

  func activate(_ id: UUID) {
    guard id != activeTabID, tabs.contains(where: { $0.id == id }) else { return }
    activeTab.setLive(false)
    propertiesFollowPane()
    activeTabID = id
    activeTab.setLive(true)
  }

  @discardableResult
  func newTab(startingAt url: URL? = nil, at index: Int? = nil) -> TabState {
    let tab = TabState(pane: makePane(url ?? activePane.currentURL), makePane: makePane)
    adopt(tab)
    tabs.insert(tab, at: min(max(index ?? (activeIndex + 1), 0), tabs.count))
    activate(tab.id)
    return tab
  }

  func index(of tabID: UUID) -> Int? { tabs.firstIndex { $0.id == tabID } }

  /// Panes showing something on the volume at `url` go to Home before it
  /// unmounts: a pane left on the disk would hold it open and list it again.
  /// (`home` is a parameter for tests, which never list the user's Home.)
  func leaveVolume(at url: URL, to home: URL = StandardLocations.home) {
    if let row = inspectedRow?.item.url, row.isFileURL, FSIdentity.isDescendant(row, of: url) {
      inspectedRow = nil
    }
    for tab in tabs {
      for pane in tab.panes
      where pane.currentURL.isFileURL
        && FSIdentity.isDescendant(pane.currentURL, of: url)
      {
        pane.navigate(to: home)
      }
    }
  }

  /// How long a window that went away may take to come back. SwiftUI needs
  /// some milliseconds; the rest is for a busy main thread.
  nonisolated static let returnGrace: Duration = .seconds(2)
  @ObservationIgnored private var retirement: Task<Void, Never>?

  /// The window went off the screen. SwiftUI may show it again at once with
  /// the same state (it does when another app hands over a file), and a
  /// retired window cannot be revived: so the work stops only after `grace`.
  /// The task holds the sidebar too, which by then may have no other owner.
  func retireUnlessShownAgain(within grace: Duration = WindowState.returnGrace) {
    retirement?.cancel()
    retirement = Task { [self, sidebar] in
      try? await Task.sleep(for: grace)
      guard !Task.isCancelled else { return }
      retire()
      withExtendedLifetime(sidebar) {}
    }
  }

  func cancelRetirement() {
    retirement?.cancel()
    retirement = nil
  }

  /// The window closed: every tab's panes stop their work (searches, sizes,
  /// network checks) and the sidebar lets go of its browsers and watchers.
  /// `close(_:)` keeps the last tab, so nothing else would retire them.
  func retire() {
    inspectedRow = nil
    for tab in tabs { tab.retire() }
    sidebar?.retire()
  }

  /// Returns false when this was the last tab (caller closes the window instead).
  @discardableResult
  func close(_ tab: TabState) -> Bool {
    guard tabs.count > 1, let index = tabs.firstIndex(where: { $0.id == tab.id }) else {
      return false
    }
    let wasActive = tab.id == activeTabID
    tab.retire()
    tabs.remove(at: index)
    if wasActive {
      let next = tabs[min(index, tabs.count - 1)]
      propertiesFollowPane()
      activeTabID = next.id
      next.setLive(true)
    }
    return true
  }

  /// New tab right after `tab`, at the same folder (and so with the same view).
  @discardableResult
  func duplicate(_ tab: TabState) -> TabState {
    let position = (index(of: tab.id) ?? tabs.count - 1) + 1
    return newTab(startingAt: tab.activePane.currentURL, at: position)
  }

  func closeOtherTabs(keeping tab: TabState) {
    activate(tab.id)
    for other in tabs where other.id != tab.id { close(other) }
  }

  /// Closes every tab before (`.left`) or after (`.right`) `tab`; `tab` becomes active.
  func closeTabs(_ side: TabSide, of tab: TabState) {
    guard let position = index(of: tab.id) else { return }
    activate(tab.id)
    let victims = side == .left ? Array(tabs[..<position]) : Array(tabs[(position + 1)...])
    for victim in victims { close(victim) }
  }

  enum TabSide { case left, right }

  func canCloseTabs(_ side: TabSide, of tab: TabState) -> Bool {
    guard let position = index(of: tab.id) else { return false }
    return side == .left ? position > 0 : position < tabs.count - 1
  }

  /// Reorder: put `id` at the position of `targetID` (before it).
  func move(_ id: UUID, before targetID: UUID) {
    guard id != targetID,
      let from = tabs.firstIndex(where: { $0.id == id }),
      let to = tabs.firstIndex(where: { $0.id == targetID })
    else { return }
    let tab = tabs.remove(at: from)
    let insertAt = to > from ? to - 1 : to
    tabs.insert(tab, at: insertAt)
  }

  func moveToEnd(_ id: UUID) {
    guard let from = tabs.firstIndex(where: { $0.id == id }) else { return }
    let tab = tabs.remove(at: from)
    tabs.append(tab)
  }

  func selectNext() {
    guard tabs.count > 1 else { return }
    activate(tabs[(activeIndex + 1) % tabs.count].id)
  }

  func selectPrevious() {
    guard tabs.count > 1 else { return }
    activate(tabs[(activeIndex - 1 + tabs.count) % tabs.count].id)
  }

  func tab(containing pane: PaneModel) -> TabState? {
    tabs.first { $0.contains(pane) }
  }

  func toggleSidebar() {
    sidebarVisibility = sidebarVisibility == .detailOnly ? .all : .detailOnly
  }

  private func adopt(_ tab: TabState) {
    for pane in tab.panes { pane.window = self }
  }
}
