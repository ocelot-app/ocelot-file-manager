import Foundation

public enum OperationKind: String, Sendable, Codable {
  case copy, move

  public var title: String {
    switch self {
    case .copy: return String(localized: "Copy")
    case .move: return String(localized: "Move")
    }
  }
}

public enum Resolution: String, Sendable, Codable, CaseIterable {
  case skip, replace, keepBoth, merge
}

/// A top-level transfer with no name clash at the destination.
public struct TransferStep: Hashable, Sendable {
  public let source: URL
  public let destination: URL
  public let isDirectory: Bool
  public let sameVolume: Bool
  /// Copying an item into its own folder: "name 2" is made without asking,
  /// since the user cannot have meant to replace the original with itself.
  public let autoKeepBoth: Bool
  /// The item as planned: an earlier step of the same operation may put
  /// another item at this path (a merge replacing it), which is not moved.
  public var sourceFingerprint: FSIdentity.Fingerprint? = nil
}

/// A top-level name clash the user must resolve before anything is mutated.
public struct Conflict: Hashable, Sendable, Identifiable {
  public var id: String { source.path }
  public let source: URL
  public let destination: URL
  /// The arriving item is a folder (a package counts as a file).
  public let incomingIsDirectory: Bool
  /// The item already there is a folder (a package counts as a file).
  public let existingIsDirectory: Bool
  public let sameVolume: Bool
  public let existingSize: Int64?
  public let existingModified: Date?
  public let incomingSize: Int64?
  public let incomingModified: Date?
  /// The item already there holds the one arriving (A/B/B into A, where A/B
  /// is its parent): it cannot be replaced, only merged into or kept beside.
  public var existingHoldsSource = false
  /// The item already there, as the user saw it: Replace trashes it only
  /// while it still matches (nil: the caller verified freshness itself).
  public var existingFingerprint: FSIdentity.Fingerprint? = nil
  /// The arriving item as planned (see `TransferStep.sourceFingerprint`).
  public var sourceFingerprint: FSIdentity.Fingerprint? = nil
  public var name: String { destination.lastPathComponent }
  /// Two folders: the clash can be merged.
  public var bothDirectories: Bool { incomingIsDirectory && existingIsDirectory }
}

public struct Rejection: Hashable, Sendable, Identifiable {
  public var id: String { source.path }
  public let source: URL
  public let reason: String

  /// How many items a message names; an alert with hundreds of lines helps nobody.
  public static let namedInSummary = 8

  /// "• name: reason" lines for the first `namedInSummary`, then "…".
  public static func summaryLines(_ rejections: [Rejection]) -> String {
    let lines = rejections.prefix(namedInSummary).map {
      "• \($0.source.lastPathComponent): \($0.reason)"
    }
    let more = rejections.count > namedInSummary ? "\n…" : ""
    return lines.joined(separator: "\n") + more
  }
}

public struct OperationPlan: Sendable {
  public let kind: OperationKind
  public let destination: URL
  public let steps: [TransferStep]
  public let conflicts: [Conflict]
  public let rejected: [Rejection]
  /// Deep item count used for progress (same-volume moves count 1 per top-level item).
  public let totalItems: Int
  /// What each source (by path) writes when it is copied rather than moved
  /// within its volume; none for an atomic move. Read by `SpaceCheck`.
  public var footprints: [String: SpaceNeed] = [:]
  /// The destination folder as it was when the plan was made; nil for a
  /// plan built without a scan. The run puts nothing into another folder
  /// that took its path meanwhile (`OperationEngine.destinationHolds`).
  public var destinationIdentity: FSIdentity.FolderIdentity? = nil
  /// False when the destination is known to have no Trash: a Replace there
  /// asks again before it deletes the old item for good.
  public var replacedGoToTrash = true

  public var isEmpty: Bool { steps.isEmpty && conflicts.isEmpty }

  /// The Replaces a run left waiting (`awaitingPermanentReplace`), as a plan of
  /// their own: run with `replacesWithoutTrash` once the user agreed.
  public func replacing(_ conflicts: [Conflict]) -> OperationPlan {
    let total = conflicts.reduce(0) { sum, conflict in
      sum
        + ConflictScanner.itemCount(
          conflict.source, isDirectory: conflict.incomingIsDirectory,
          atomic: kind == .move && conflict.sameVolume)
    }
    var plan = OperationPlan(
      kind: kind, destination: destination, steps: [], conflicts: conflicts, rejected: [],
      totalItems: total)
    plan.destinationIdentity = destinationIdentity
    return plan
  }
}

/// Pre-flight for copy/move. Runs BEFORE any mutation: the engine never asks mid-flight.
public struct ConflictScanner: Sendable {
  public init() {}

  public func scan(kind: OperationKind, sources: [URL], destination: URL) -> OperationPlan {
    var steps: [TransferStep] = []
    var conflicts: [Conflict] = []
    var rejected: [Rejection] = []
    var total = 0
    var footprints: [String: SpaceNeed] = [:]
    let caseSensitive =
      (try? destination.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
        .volumeSupportsCaseSensitiveNames) ?? false

    // An item named twice (search results group it under two folders) or
    // listed beside its own parent transfers once, with the parent.
    // Plans keep the caller's spelling (it lands in the records); the checks
    // below compare by identity and by path components.
    // Gone since it was chosen (deleted or moved outside Ocelot, or by an
    // operation that ran first): every item would fail with a misleading
    // "no such file" naming the source, so the plan says what happened.
    guard Self.isFolder(destination) else {
      let reason = String(localized: "The destination folder no longer exists.")
      return OperationPlan(
        kind: kind, destination: destination, steps: [], conflicts: [],
        rejected: sources.map { Rejection(source: $0, reason: reason) }, totalItems: 0)
    }
    // Read before any target is looked at: a folder put there during the
    // scan is then not the one planned for.
    let destinationIdentity = FSIdentity.FolderIdentity.of(destination)
    let chosen = FSIdentity.outermost(sources)
    let alreadyThere = chosen.map { Self.isAlreadyThere($0, in: destination) }
    // Names claimed at the destination, as the volume sees them
    // (`FileNameKey`): by an earlier source, and from the start by every
    // source that is in the destination already. Another source of that name
    // lands beside it; offered as a clash, Replace would trash an item the
    // user chose for this very transfer.
    var plannedNames = Set(
      zip(chosen, alreadyThere).filter(\.1).map {
        Self.nameKey($0.0.lastPathComponent, caseSensitive: caseSensitive)
      })
    for (source, isThere) in zip(chosen, alreadyThere) {
      if let reason = Self.rejection(of: source, into: destination, kind: kind) {
        rejected.append(Rejection(source: source, reason: reason))
        continue
      }
      let nameTaken = !plannedNames.insert(
        Self.nameKey(source.lastPathComponent, caseSensitive: caseSensitive)
      ).inserted
      let placement = Self.placement(
        of: source, into: destination, kind: kind, nameTaken: nameTaken, alreadyThere: isThere)
      switch placement {
      case .nothingToDo:
        continue
      case .step(let step, let measured):
        steps.append(step)
        total += measured.items
        footprints[source.path] = measured.need
      case .conflict(let conflict, let measured):
        conflicts.append(conflict)
        total += measured.items
        footprints[source.path] = measured.need
      }
    }

    var plan = OperationPlan(
      kind: kind, destination: destination,
      steps: steps, conflicts: conflicts, rejected: rejected, totalItems: total,
      footprints: footprints, destinationIdentity: destinationIdentity)
    // All of them lie in one folder, so one lookup answers for each.
    if let first = conflicts.first {
      plan.replacedGoToTrash = FileOperations.hasTrash(for: first.destination)
    }
    return plan
  }

  /// The source already IS the item at its target (it lies in the destination,
  /// or is the same file reached through a link).
  private static func isAlreadyThere(_ source: URL, in destination: URL) -> Bool {
    if FSIdentity.isSameFile(source.deletingLastPathComponent(), destination) { return true }
    let target = destination.appendingPathComponent(source.lastPathComponent)
    return FSIdentity.exists(target) && FSIdentity.isSameFile(source, target)
  }

  /// A folder, or a link to one: the pane may stand in a folder entered through a link.
  private static func isFolder(_ url: URL) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
      && isDirectory.boolValue
  }

  /// Why `source` cannot go into `destination` at all, or nil.
  private static func rejection(of source: URL, into destination: URL, kind: OperationKind)
    -> String?
  {
    guard FSIdentity.exists(source) else {  // a broken link is still an item to copy
      return String(localized: "The item no longer exists.")
    }
    // Copying the Trash or an essential folder out is harmless; moving one
    // would take the Trash, a disk or the account's folders with it.
    if kind == .move, let refusal = EssentialFolders.refusal(of: [source]) {
      return FileOperations.reason(for: refusal)
    }
    // Data-loss guard: never transfer an item into itself or its own descendant.
    if FSIdentity.isDescendant(destination, of: source) {
      return String(localized: "The destination is inside the item being transferred.")
    }
    return nil
  }

  private enum Placement {
    case nothingToDo
    case step(TransferStep, Measured)
    case conflict(Conflict, Measured)
  }

  private static func placement(
    of source: URL, into destination: URL, kind: OperationKind, nameTaken: Bool,
    alreadyThere: Bool
  ) -> Placement {
    let values = try? source.resourceValues(forKeys: [
      .isDirectoryKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey,
    ])
    let isDir = (values?.isDirectory ?? false) && !(values?.isPackage ?? false)
    let sameVolume = FSIdentity.sameVolume(source, destination)
    let target = destination.appendingPathComponent(source.lastPathComponent, isDirectory: isDir)
    let atomic = kind == .move && sameVolume
    func step(autoKeepBoth: Bool, atomic: Bool) -> Placement {
      .step(
        TransferStep(
          source: source, destination: target, isDirectory: isDir, sameVolume: sameVolume,
          autoKeepBoth: autoKeepBoth, sourceFingerprint: FSIdentity.Fingerprint.of(source)),
        measure(source, isDirectory: isDir, atomic: atomic))
    }
    // The source already is the item at the target: a move is nothing, a
    // copy is a duplicate. Replacing it would trash the source itself.
    if alreadyThere {
      return kind == .move ? .nothingToDo : step(autoKeepBoth: true, atomic: false)
    }
    // Two sources with one name (from different folders): the second lands as
    // "name 2" instead of failing on the first or replacing it.
    if nameTaken { return step(autoKeepBoth: true, atomic: atomic) }
    guard FSIdentity.exists(target) else { return step(autoKeepBoth: false, atomic: atomic) }
    let existing = try? target.resourceValues(forKeys: [
      .isDirectoryKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey,
    ])
    let existingIsDir = (existing?.isDirectory ?? false) && !(existing?.isPackage ?? false)
    let conflict = Conflict(
      source: source, destination: target, incomingIsDirectory: isDir,
      existingIsDirectory: existingIsDir, sameVolume: sameVolume,
      existingSize: existing?.fileSize.map { Int64($0) },
      existingModified: existing?.contentModificationDate,
      incomingSize: values?.fileSize.map { Int64($0) },
      incomingModified: values?.contentModificationDate,
      existingHoldsSource: FSIdentity.holds(target, source),
      existingFingerprint: FSIdentity.Fingerprint.of(target),
      sourceFingerprint: FSIdentity.Fingerprint.of(source))
    return .conflict(conflict, measure(source, isDirectory: isDir, atomic: atomic))
  }

  static func nameKey(_ name: String, caseSensitive: Bool) -> String {
    FileNameKey.key(name, caseSensitive: caseSensitive)
  }

  /// One source's progress items (`itemCount`) and what it writes, from one walk.
  struct Measured {
    var items: Int
    var need: SpaceNeed
  }

  /// `itemCount` and the bytes the same walk sees. An atomic move writes
  /// nothing and is not walked. A package is one progress item, but its
  /// contents are written all the same, so they are added up.
  static func measure(_ url: URL, isDirectory: Bool, atomic: Bool) -> Measured {
    guard !atomic else { return Measured(items: 1, need: SpaceNeed()) }
    let values = try? url.resourceValues(forKeys: [.isPackageKey, .fileSizeKey])
    guard isDirectory else {
      let need =
        values?.isPackage == true
        ? packageNeed(url) : SpaceNeed(bytes: Int64(values?.fileSize ?? 0), items: 1)
      return Measured(items: 1, need: need)
    }
    var measured = Measured(items: 1, need: SpaceNeed(items: 1))
    let keys: [URLResourceKey] = [.isPackageKey, .fileSizeKey]
    guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys)
    else { return measured }
    for case let child as URL in enumerator {
      measured.items += 1
      let childValues = try? child.resourceValues(forKeys: Set(keys))
      if childValues?.isPackage == true {
        enumerator.skipDescendants()
        measured.need += packageNeed(child)
      } else {
        measured.need += SpaceNeed(bytes: Int64(childValues?.fileSize ?? 0), items: 1)
      }
      if measured.items.isMultiple(of: Cooperative.cancellationStride), Task.isCancelled { break }
    }
    return measured
  }

  /// Everything inside a package, the package folder included.
  private static func packageNeed(_ package: URL) -> SpaceNeed {
    var need = SpaceNeed(items: 1)
    guard
      let enumerator = FileManager.default.enumerator(
        at: package, includingPropertiesForKeys: [.fileSizeKey])
    else { return need }
    for case let child as URL in enumerator {
      let size = (try? child.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
      need += SpaceNeed(bytes: Int64(size), items: 1)
      if need.items.isMultiple(of: Cooperative.cancellationStride), Task.isCancelled { break }
    }
    return need
  }

  /// Items the engine will touch for one source: 1 for atomic moves and files,
  /// 1 + every descendant (packages count as one) for copies. A cancelled task
  /// stops counting (the total is only used for progress).
  public static func itemCount(_ url: URL, isDirectory: Bool, atomic: Bool) -> Int {
    guard isDirectory, !atomic else { return 1 }
    var count = 1
    if let enumerator = FileManager.default.enumerator(
      at: url, includingPropertiesForKeys: [], options: [.skipsPackageDescendants])
    {
      for case _ as URL in enumerator {
        count += 1
        if count.isMultiple(of: Cooperative.cancellationStride), Task.isCancelled { break }
      }
    }
    return count
  }
}
