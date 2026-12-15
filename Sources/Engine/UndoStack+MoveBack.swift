import Foundation

extension UndoStack {
  /// Back to front, each item only while it is still the one the move put
  /// there. A move back to another volume copies; its bar covers all the
  /// items, each one's counts after those of the items before it.
  static func moveBack(_ records: [MoveRecord], using operations: FileOperations) throws
    -> FileOp
  {
    let counts = operations.transfer == nil ? [] : records.map { itemCount($0, operations) }
    let total = counts.reduce(0, +)
    var doneBefore = 0
    var back: [MoveRecord] = []
    var index = records.count
    func stop(_ failed: URL, _ failure: Failure) -> UndoError {
      let untried = Array(records[..<(failure.retry ? index + 1 : index)])
      return .partial(
        inverse: back.isEmpty ? nil : .move(back.reversed()),
        remaining: untried.isEmpty ? nil : .move(untried), failed: failed,
        reason: failure.reason)
    }
    for (position, record) in records.enumerated().reversed() {
      index = position
      var itemOperations = operations
      if let hooks = operations.transfer {
        itemOperations.transfer = hooks.offset(by: doneBefore, total: total)
        doneBefore += counts[position]
      }
      // Only the item the move put there: another under that name since is
      // the user's, and moving it away would be a move nobody asked for.
      if let failure = refusal(record.fingerprint, at: record.to) {
        throw stop(record.to, failure)
      }
      // Said as it is, before a copy would fail with "no such file" about
      // an item that is right there.
      if isAway(record.from) {
        throw stop(
          record.to,
          Failure(
            reason: String(localized: "The disk it goes back to is not connected."), retry: true))
      }
      do {
        back.append(try restore(record, using: itemOperations))
      } catch {
        // The way back needs both disks: the one the item is on and the one it came from.
        let why = Self.failure(error, at: record.to)
        throw stop(record.to, Failure(reason: why.reason, retry: why.retry || isAway(record.from)))
      }
    }
    return .move(back.reversed())
  }

  /// One item back where it came from, under a keep-both name if that is taken.
  private static func restore(_ record: MoveRecord, using operations: FileOperations) throws
    -> MoveRecord
  {
    let restored = try operations.moveItem(
      record.to, into: record.from.deletingLastPathComponent(),
      preferredName: record.from.lastPathComponent)
    return record.to.isFileURL
      ? MoveRecord.of(from: record.to, to: restored) : MoveRecord(from: record.to, to: restored)
  }

  /// How many steps the bar counts for `record`: one for a rename, every
  /// entry for a copy to another volume.
  private static func itemCount(_ record: MoveRecord, _ operations: FileOperations) -> Int {
    let folder = record.from.deletingLastPathComponent()
    guard record.to.isFileURL, !operations.isSameVolume(record.to, folder) else { return 1 }
    let values = try? record.to.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
    let isFolder = (values?.isDirectory ?? false) && !(values?.isPackage ?? false)
    return ConflictScanner.itemCount(record.to, isDirectory: isFolder, atomic: false)
  }
}

extension FileOp {
  /// True when undoing it (or redoing it) copies to another local volume,
  /// and no part of it is on a server: such a step runs as a transfer, with
  /// a bar and Cancel, and a server's calls must not hold the task the copy
  /// runs on. Reads the disk: call it off the main actor.
  public func movesAcrossVolumes(using operations: FileOperations) -> Bool {
    guard !affectedDirectories.contains(where: RemoteURL.isRemote) else { return false }
    return moveRecords.contains { record in
      !operations.isSameVolume(record.to, record.from.deletingLastPathComponent())
    }
  }

  private var moveRecords: [MoveRecord] {
    switch self {
    case .move(let records): return records
    case .composite(_, let parts): return parts.flatMap(\.moveRecords)
    default: return []
    }
  }
}
