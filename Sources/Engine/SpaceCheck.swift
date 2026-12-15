import Foundation

/// What a copy, a move to another volume or an extraction is about to write.
/// Measured before anything is written, so a volume without room is said at
/// once instead of after half of the data, and a startup disk is never
/// filled to the last byte (every other app then fails to save).
public struct SpaceNeed: Sendable, Equatable {
  /// The items' logical sizes, added up.
  public var bytes: Int64
  /// Files and folders: each takes at least one allocation block.
  public var items: Int

  public init(bytes: Int64 = 0, items: Int = 0) {
    self.bytes = bytes
    self.items = items
  }

  /// APFS and HFS+ allocate 4 KB blocks: a tiny file still takes one, and a
  /// file's last block is partly empty. One block per item over-counts a
  /// little, which is the safe side for a question asked before writing.
  static let blockSize: Int64 = 4_096

  /// What the items take on disk, at most.
  public var onDisk: Int64 {
    let (blocks, blocksOverflowed) = Int64(items).multipliedReportingOverflow(by: Self.blockSize)
    let (total, totalOverflowed) = bytes.addingReportingOverflow(blocks)
    return blocksOverflowed || totalOverflowed ? Int64.max : total
  }

  public static func + (lhs: SpaceNeed, rhs: SpaceNeed) -> SpaceNeed {
    let (bytes, overflowed) = lhs.bytes.addingReportingOverflow(rhs.bytes)
    return SpaceNeed(bytes: overflowed ? Int64.max : bytes, items: lhs.items &+ rhs.items)
  }

  public static func += (lhs: inout SpaceNeed, rhs: SpaceNeed) { lhs = lhs + rhs }
}

/// The volume a transfer or extraction writes to has less room than it needs.
public struct SpaceShortfall: Error, Sendable, Equatable {
  /// The volume's name as the system shows it, nil when it does not say.
  public let volumeName: String?
  public let needed: Int64
  public let available: Int64
}

/// The two questions `SpaceCheck` asks a volume. Tests answer them without
/// a disk of the right size (their temporary folder clones every copy).
public struct VolumeSpace: Sendable {
  public var available: @Sendable (URL) -> Int64?
  public var clones: @Sendable (URL) -> Bool

  public init(
    available: @escaping @Sendable (URL) -> Int64?, clones: @escaping @Sendable (URL) -> Bool
  ) {
    self.available = available
    self.clones = clones
  }

  public static let system = VolumeSpace(
    available: { SpaceCheck.available(at: $0) }, clones: { SpaceCheck.clones(onVolumeOf: $0) })
}

public enum SpaceCheck {
  /// Nil when `need` fits on the volume holding `folder`, or when the volume
  /// does not say how much room it has (a server, some network shares):
  /// then the write itself reports a full disk, as it always did.
  /// Blocking (one volume query): call it off the main actor.
  public static func shortfall(
    of need: SpaceNeed, onVolumeOf folder: URL, space: VolumeSpace = .system
  ) -> SpaceShortfall? {
    guard folder.isFileURL, need.bytes > 0 || need.items > 0,
      let free = space.available(folder)
    else { return nil }
    let needed = need.onDisk
    guard needed > free else { return nil }
    return SpaceShortfall(volumeName: volumeName(of: folder), needed: needed, available: free)
  }

  /// The room the system would give: purgeable space (caches, local
  /// snapshots) counts, as in the system's own figure. Asked once per operation, never
  /// in a loop: this figure makes the system ask every cache owner.
  /// Some network volumes answer 0 for it; their plain free space is used then.
  public static func available(at folder: URL) -> Int64? {
    let fresh = FSAccess.uncached(folder)
    let values = try? fresh.resourceValues(forKeys: [
      .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
    ])
    if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 {
      return important
    }
    return values?.volumeAvailableCapacity.map { Int64($0) }
  }

  /// What a planned copy or move writes to its destination volume. A move
  /// within a volume writes nothing (it renames); so does a copy within a
  /// volume that clones files (APFS), which shares the blocks until one side
  /// changes. A conflict counts unless it was answered Skip; a merged folder
  /// counts whole, the safe side.
  public static func need(
    of plan: OperationPlan, resolutions: [Conflict.ID: Resolution], destinationClones: Bool
  ) -> SpaceNeed {
    func writes(sameVolume: Bool) -> Bool {
      guard sameVolume else { return true }
      return plan.kind == .copy && !destinationClones
    }
    var total = SpaceNeed()
    for step in plan.steps where writes(sameVolume: step.sameVolume) {
      total += plan.footprints[step.source.path] ?? SpaceNeed()
    }
    for conflict in plan.conflicts where writes(sameVolume: conflict.sameVolume) {
      guard let answer = resolutions[conflict.id], answer != .skip else { continue }
      total += plan.footprints[conflict.source.path] ?? SpaceNeed()
    }
    return total
  }

  /// Whether copies onto the volume holding `folder` are clones.
  public static func clones(onVolumeOf folder: URL) -> Bool {
    let values = try? folder.resourceValues(forKeys: [.volumeSupportsFileCloningKey])
    return values?.volumeSupportsFileCloning ?? false
  }

  private static func volumeName(of folder: URL) -> String? {
    let values = try? folder.resourceValues(forKeys: [.volumeLocalizedNameKey])
    return values?.volumeLocalizedName
  }
}
