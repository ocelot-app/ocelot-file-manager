import Foundation

/// Replace never leaves the place empty. The arriving item is copied whole
/// under a hidden name beside the item it replaces; only then does that item
/// go to the Trash, and the copy takes its name. A copy that fails or is
/// cancelled is discarded, and the item in place was never touched. Where
/// nothing is copied (a move within a volume), or a hidden copy could not
/// be renamed, the item is set aside first and put back when the arriving
/// one did not come.
extension OperationEngine {
  /// One Replace: a conflict the user answered, or a child met while merging.
  struct Replacement {
    let source: URL
    let existing: URL
    let isDirectory: Bool
    let sameVolume: Bool
    /// The item the conflict sheet showed; nil for a merge policy, which
    /// names no single item.
    let shown: FSIdentity.Fingerprint?
  }

  enum ReplaceOutcome {
    /// Replaced, or refused with the reason recorded: nothing more to ask.
    case settled
    /// The item in place has no Trash to go to and the user has not agreed
    /// to delete it for good. Nothing changed.
    case needsPermanentDeletion
  }

  /// Where the replaced item waits until the arriving one is in place.
  private enum Aside {
    case trashed([TrashRecord])
    /// Under a hidden name beside its place: no Trash, the user agreed to
    /// delete it. Deleted only once the arriving item has its name.
    case parked(URL)
  }

  private struct NeedsPermanentDeletion: Error {}

  func replace(_ conflict: Conflict, state: inout RunState) {
    guard !FSIdentity.holds(conflict.destination, conflict.source) else {
      state.fail(conflict.source, OperationEngineError.replacedItemHoldsSource(name: conflict.name))
      return
    }
    // Asked before the copy, so that a volume without a Trash costs one
    // copy, not two: the first would be discarded while the user decides.
    if !state.replacesWithoutTrash, !FileOperations.hasTrash(for: conflict.destination) {
      state.awaitPermanentReplace(conflict)
      return
    }
    let replacement = Replacement(
      source: conflict.source, existing: conflict.destination,
      isDirectory: conflict.incomingIsDirectory, sameVolume: conflict.sameVolume,
      shown: conflict.existingFingerprint)
    if install(replacement, state: &state) == .needsPermanentDeletion {
      state.record.awaitingPermanentReplace.append(conflict)
    }
  }

  func install(_ item: Replacement, state: inout RunState) -> ReplaceOutcome {
    // Only what the sheet showed is destroyed: checked here, before any
    // work, and again when the item is set aside.
    guard item.shown?.stillMatches(item.existing) ?? true else {
      state.fail(
        item.source,
        OperationEngineError.replacedItemChanged(name: item.existing.lastPathComponent))
      return .settled
    }
    state.begin(item.source.lastPathComponent)
    let copies = state.kind == .copy || !item.sameVolume
    return copies && Self.canStage(item)
      ? installStaged(item, state: &state) : installInPlace(item, state: &state)
  }

  /// A locked item passes its flag to the copy, which then can be neither
  /// renamed nor removed; a folder that takes new items but cannot be read
  /// (a drop box) allows no rename either. Both are copied straight to the name.
  private static func canStage(_ item: Replacement) -> Bool {
    !FileCopier.isLocked(item.source)
      && !FileCopier.isWriteOnly(item.existing.deletingLastPathComponent())
  }

  // MARK: Copy first, then swap

  private func installStaged(_ item: Replacement, state: inout RunState) -> ReplaceOutcome {
    let staging = item.existing.deletingLastPathComponent().appendingPathComponent(
      StagingLedger.stagingName(), isDirectory: item.isDirectory)
    let note = StagingLedger.note(staging)
    defer { note.close() }
    let moves = state.kind == .move
    if moves { state.copied = CopiedEntries() }
    defer { state.copied = nil }
    do {
      try copyTree(item.source, to: staging, state: &state)
      guard !state.record.cancelled else {
        discard(staging, state: &state)
        return .settled
      }
      try swap(staging, in: item, state: &state)
    } catch is CancellationError {
      state.record.cancelled = true  // Cancel inside a file: nothing failed
      discard(staging, state: &state)
      return .settled
    } catch is NeedsPermanentDeletion {
      discard(staging, state: &state)
      return .needsPermanentDeletion
    } catch {
      discard(staging, state: &state)
      state.fail(item.source, Self.naming(item.existing, for: staging, in: error))
      return .settled
    }
    state.copied?.copyMoved(from: staging, to: item.existing)
    if moves { finishMoveAcrossVolumes(item.source, to: item.existing, state: &state) }
    return .settled
  }

  /// `error` as if the copy had been made straight to its name: a message
  /// that names the hidden copy tells the user nothing.
  static func naming(_ target: URL, for staging: URL, in error: Error) -> Error {
    let original = error as NSError
    guard let path = original.userInfo[NSFilePathErrorKey] as? String,
      path == staging.path || path.hasPrefix(staging.path + "/")
    else { return error }
    var info = original.userInfo
    info[NSFilePathErrorKey] = target.path + path.dropFirst(staging.path.count)
    return NSError(domain: original.domain, code: original.code, userInfo: info)
  }

  /// The whole copy takes the name; the item that had it goes aside first
  /// and comes back when the name could not be taken.
  private func swap(_ staging: URL, in item: Replacement, state: inout RunState) throws {
    let aside = try setAside(item, agreed: state.replacesWithoutTrash)
    do {
      try fm.moveItem(at: staging, to: item.existing)
    } catch {
      putBack(aside, to: item, state: &state)
      throw error
    }
    if case .trashed(let records) = aside { state.record.didTrash(records) }
    state.record.forgetCreated(at: staging)
    state.record.didCreate(.of(item.existing))
    dispose(of: aside, replacedBy: item, state: &state)
  }

  /// The hidden copy is this run's own, under a name nothing else uses, and
  /// repeats what is still at the source.
  private func discard(_ staging: URL, state: inout RunState) {
    try? fm.removeItem(at: staging)
    state.record.forgetCreated(at: staging)
  }

  // MARK: Set aside first, put back on failure

  private func installInPlace(_ item: Replacement, state: inout RunState) -> ReplaceOutcome {
    let aside: Aside
    do {
      aside = try setAside(item, agreed: state.replacesWithoutTrash)
    } catch is NeedsPermanentDeletion {
      return .needsPermanentDeletion
    } catch {
      state.fail(item.source, error)
      return .settled
    }
    // Before the transfer, as Undo walks the journal backwards.
    if case .trashed(let records) = aside { state.record.didTrash(records) }
    let arrived = transfer(
      item.source, to: item.existing, isDirectory: item.isDirectory,
      sameVolume: item.sameVolume, state: &state)
    if arrived {
      dispose(of: aside, replacedBy: item, state: &state)
    } else if !FSIdentity.exists(item.existing) {
      putBack(aside, to: item, state: &state)
    } else if case .parked(let parked) = aside {
      // A partial copy has the name: the item stays beside it, in sight.
      keepVisible(parked, as: item, state: &state)
    }
    return .settled
  }

  // MARK: The replaced item

  private func setAside(_ item: Replacement, agreed: Bool) throws -> Aside {
    // The copy may have taken minutes.
    guard item.shown?.stillMatches(item.existing) ?? true else {
      throw OperationEngineError.replacedItemChanged(name: item.existing.lastPathComponent)
    }
    do {
      return .trashed(try fileOperations.trash([item.existing]))
    } catch let error as FileOperationError where Self.isNoTrash(error) {
      guard agreed else { throw NeedsPermanentDeletion() }
      let parked = item.existing.deletingLastPathComponent().appendingPathComponent(
        StagingLedger.stagingName())
      try fm.moveItem(at: item.existing, to: parked)
      return .parked(parked)
    }
  }

  static func isNoTrash(_ error: FileOperationError) -> Bool {
    switch error {
    case .noTrashOnVolume, .untrashable: return true
    default: return false
    }
  }

  /// The Replace did not happen: the item returns to its place. One that
  /// cannot return stays where the report and Undo can find it.
  private func putBack(_ aside: Aside, to item: Replacement, state: inout RunState) {
    switch aside {
    case .trashed(let records):
      var returned: [TrashRecord] = []
      for record in records where (try? fm.moveItem(at: record.trashed, to: record.original)) != nil
      {
        returned.append(record)
      }
      state.record.forgetTrashed(returned)
      // Recorded, if it was not yet: Undo brings back what stays in the Trash.
      let left = records.filter { !returned.contains($0) && !state.record.trashed.contains($0) }
      state.record.didTrash(left)
    case .parked(let parked):
      if (try? fm.moveItem(at: parked, to: item.existing)) == nil {
        keepVisible(parked, as: item, state: &state)
      }
    }
  }

  /// The arriving item has the name: an item parked for deletion goes now.
  private func dispose(of aside: Aside, replacedBy item: Replacement, state: inout RunState) {
    guard case .parked(let parked) = aside else { return }
    do {
      try fm.removeItem(at: parked)
    } catch {
      keepVisible(parked, as: item, state: &state)
    }
  }

  /// A parked item that can neither return nor go must not stay hidden:
  /// it gets a free name beside its old one, and the report says which.
  private func keepVisible(_ parked: URL, as item: Replacement, state: inout RunState) {
    let folder = item.existing.deletingLastPathComponent()
    let visible = KeepBothNamer.uniqueURL(
      for: item.existing, in: folder, isDirectory: item.isDirectory
    ) { FSIdentity.exists($0) }
    let name = (try? fm.moveItem(at: parked, to: visible)) != nil ? visible : parked
    state.report(
      item.source,
      String(
        localized:
          "The item that was there before is kept as “\(NameDirection.isolated(name.lastPathComponent))”."
      ))
  }
}
