import Foundation

/// Decides what a drag-and-drop transfer may do BEFORE the pane hands it to
/// the OperationCenter. Pure file-system probes (stat, identity), so callers
/// run it off the main actor: a drop onto a dead network share must not freeze
/// the UI. ConflictScanner re-checks the self/descendant rule at plan time.
public enum DropPreflight {
  public enum Outcome: Equatable, Sendable {
    /// `sources` are the items that will actually move or copy.
    case transfer(sources: [URL], sameVolume: Bool)
    /// Every item is already in the destination folder: nothing to do, no error.
    case alreadyThere
    /// Nothing can be transferred (vanished items, or a folder dropped into itself).
    case rejected
  }

  /// `duplicating`: the user asked for a copy by its key, so an item dropped
  /// into its own folder gets one beside it.
  public static func plan(
    _ dropped: [URL], into destination: URL, duplicating: Bool = false
  ) -> Outcome {
    let target = destination.standardizedFileURL
    // stale URLs: skip silently
    let existing = dropped.map(\.standardizedFileURL).filter { FSIdentity.exists($0) }
    guard !existing.isEmpty else { return .rejected }

    // A folder dropped into itself or its own descendant: nothing to do when
    // that is all there is; beside other items it stays in the list, so the
    // plan rejects it by name instead of dropping it in silence.
    let movable = existing.filter { !FSIdentity.isDescendant(target, of: $0) }
    guard !movable.isEmpty else { return .rejected }

    // Dropping items back where they already are is a no-op unless a copy was
    // asked for — also when the same file is reached through a linked folder.
    let relocating = existing.filter { source in
      if duplicating { return true }
      let landing = target.appendingPathComponent(source.lastPathComponent)
      return !FSIdentity.isSameFile(source.deletingLastPathComponent(), target)
        && !(FSIdentity.exists(landing) && FSIdentity.isSameFile(source, landing))
    }
    guard !relocating.isEmpty else { return .alreadyThere }

    let sameVolume = relocating.allSatisfy { FSIdentity.sameVolume($0, target) }
    return .transfer(sources: relocating, sameVolume: sameVolume)
  }
}
