/// Insurance against a hypothetical race, never reproduced (the `tab-race`
/// QA probe, on 2026-12-19, kept every tab's folder): the sidebar mirrors the
/// active pane's folder by setting its selection, and a change of the
/// selection navigates the active pane. If the active pane changed between
/// the mirror and the reaction to it (a tab switch, a click into the other
/// pane), the reaction would send the new pane to the old pane's folder.
///
/// The sidebar notes each selection it sets itself and for which pane, and
/// skips only its own mirror of another pane's folder. A selection the user
/// makes always navigates, and clears what is noted, so a stale note can
/// never swallow a click.
struct SidebarMirror {
  private struct Entry {
    let id: String
    let pane: ObjectIdentifier
  }

  /// Mirrors still waiting for their change to be reported. A change is
  /// reported once, so the list stays short; the cap only bounds it if
  /// SwiftUI ever coalesces changes without reporting them.
  private static let maxPending = 16
  private var pending: [Entry] = []

  /// The sidebar sets its selection to `id` to show the folder of `pane`.
  mutating func willMirror(_ id: String, for pane: ObjectIdentifier) {
    if pending.count >= Self.maxPending { pending.removeFirst() }
    pending.append(Entry(id: id, pane: pane))
  }

  /// The selection became `id` while `activePane` is active. False only for
  /// the sidebar's own mirror of another pane's folder.
  mutating func shouldChoose(_ id: String?, activePane: ObjectIdentifier) -> Bool {
    guard let index = pending.firstIndex(where: { $0.id == id }) else {
      pending.removeAll()  // the user's own choice: nothing noted before it still applies
      return true
    }
    let entry = pending[index]
    pending.removeFirst(index + 1)  // earlier mirrors were overtaken by this one
    return entry.pane == activePane
  }
}
