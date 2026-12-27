import Foundation
import Observation

/// The conflict sheet's state: one clash at a time,
/// the item already there next to the one arriving, a decision per item or
/// one for all that remain. Nothing is mutated until the last decision.
@MainActor
@Observable
final class ConflictWalkthrough {
  enum Side { case existing, incoming }

  /// Which card gets the "newer" / "larger" badge.
  struct Comparison: Equatable {
    var newer: Side?
    var larger: Side?
  }

  /// FAT, exFAT and many SMB servers keep times to 2 s: closer is "same time".
  static let sameTimeTolerance: TimeInterval = 2

  let conflicts: [Conflict]
  private(set) var position = 0
  private(set) var resolutions: [Conflict.ID: Resolution] = [:]
  /// "Do the same for the other N".
  var applyToRest = false
  /// Files that exist in both of two merged folders (one setting for the operation).
  var mergePolicy: Resolution = .keepBoth

  init(conflicts: [Conflict]) {
    self.conflicts = conflicts
  }

  var current: Conflict? { position < conflicts.count ? conflicts[position] : nil }
  var isFinished: Bool { position >= conflicts.count }
  /// Clashes after the one on screen.
  var remaining: Int { max(0, conflicts.count - position - 1) }

  func choose(_ resolution: Resolution) {
    guard let current else { return }
    resolutions[current.id] = Self.effectiveResolution(resolution, for: current)
    position += 1
    guard applyToRest else { return }
    for conflict in conflicts[position...] {
      resolutions[conflict.id] = Self.effectiveResolution(resolution, for: conflict)
    }
    position = conflicts.count
  }

  /// Merge only means something for two folders, and an item that holds the
  /// arriving one cannot be replaced: such choices keep both instead.
  static func effectiveResolution(_ resolution: Resolution, for conflict: Conflict) -> Resolution {
    if resolution == .merge && !conflict.bothDirectories { return .keepBoth }
    if resolution == .replace && conflict.existingHoldsSource { return .keepBoth }
    return resolution
  }

  /// The buttons right to left after Stop, the default last (Return).
  static func choices(for conflict: Conflict) -> [Resolution] {
    let all: [Resolution] =
      conflict.bothDirectories
      ? [.skip, .replace, .keepBoth, .merge] : [.skip, .replace, .keepBoth]
    return conflict.existingHoldsSource ? all.filter { $0 != .replace } : all
  }

  /// Whether the sheet says that Replace moves the old item to the Trash: not
  /// where Replace is not offered, nor where there is no Trash to find it in.
  static func saysReplacedGoToTrash(_ conflict: Conflict, in plan: OperationPlan) -> Bool {
    plan.replacedGoToTrash && choices(for: conflict).contains(.replace)
  }

  /// Return never destroys anything: two folders merge (nothing inside is
  /// overwritten unless asked), two files are both kept.
  static func defaultChoice(for conflict: Conflict) -> Resolution {
    conflict.bothDirectories ? .merge : .keepBoth
  }

  static func comparison(_ conflict: Conflict) -> Comparison {
    var result = Comparison()
    if let existing = conflict.existingModified, let incoming = conflict.incomingModified,
      abs(existing.timeIntervalSince(incoming)) > sameTimeTolerance
    {
      result.newer = incoming > existing ? .incoming : .existing
    }
    if !conflict.incomingIsDirectory, !conflict.existingIsDirectory,
      let existing = conflict.existingSize, let incoming = conflict.incomingSize,
      existing != incoming
    {
      result.larger = incoming > existing ? .incoming : .existing
    }
    return result
  }
}
