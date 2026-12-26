import Foundation

/// A move to another volume is a copy followed by removing the original,
/// and minutes can pass in between: an editor saves, a download lands, a
/// sync client replaces a file. Removing the original whole would destroy
/// those, past the Trash, while the report says "moved". So every entry is
/// fingerprinted just before it is read, and the original is removed entry
/// by entry, bottom up, and only entries still as they were read. Whatever
/// changed or appeared stays where it was, with the folders that hold it.
extension OperationEngine {
  func moveAcrossVolumes(_ source: URL, to target: URL, state: inout RunState) throws {
    state.copied = CopiedEntries()
    defer { state.copied = nil }
    try copyTree(source, to: target, state: &state)
    guard !state.record.cancelled else { return }
    finishMoveAcrossVolumes(source, to: target, state: &state)
  }

  /// The copy at `target` is whole: the originals it was read from go.
  func finishMoveAcrossVolumes(_ source: URL, to target: URL, state: inout RunState) {
    guard let copied = state.copied else { return }
    let leftovers = copied.removeOriginals()
    if leftovers.unmatched > 0 {
      state.report(
        source,
        String(
          localized:
            "Copied, but \(leftovers.unmatched) items whose copy doesn’t match stay in the original place too."
        ))
    }
    // An item left out explains why its folders stay: no second reason is given.
    if leftovers.changed, !copied.leftOutSpecialFile {
      state.report(
        source,
        String(
          localized:
            "Copied, but items that changed during the move stay in the original place too."))
    }
    if let reason = leftovers.failure {
      state.report(
        source,
        String(localized: "Copied, but the original could not be removed completely: \(reason)"))
    }
    // The copy is complete, so it is the moved item whatever stayed behind:
    // Undo brings it back beside the leftovers under a keep-both name
    // instead of trashing the only whole copy.
    state.record.copyBecameMove(MoveRecord.of(from: source, to: target))
  }
}

extension OperationEngine {
  /// Undo of a move to another volume, for one item to `target` (a free
  /// name): the same copy, check and removal. A Cancel or a failure leaves
  /// the original as it was and removes the partial copy, which this run
  /// made under a free name and which only repeats what is still there.
  public func moveBack(_ item: URL, to target: URL, hooks: TransferHooks?) throws {
    let values = try item.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
    let isFolder = (values.isDirectory ?? false) && !(values.isPackage ?? false)
    var state = RunState(
      kind: .move, total: ConflictScanner.itemCount(item, isDirectory: isFolder, atomic: false),
      progress: hooks?.progress ?? { @Sendable _ in })
    state.begin(item.lastPathComponent)
    do {
      try moveAcrossVolumes(item, to: target, state: &state)
    } catch {
      try discardPartialCopy(state.record, after: error)
    }
    if state.record.cancelled { try discardPartialCopy(state.record, after: CancellationError()) }
    for note in state.record.failures { hooks?.note(note) }
  }

  /// Rethrows `original`, or names the partial copy when it could not go.
  private func discardPartialCopy(_ record: CompletedRecord, after original: Error) throws -> Never
  {
    let made = record.created.map(\.url).filter(FSIdentity.exists)
    do {
      for url in made { try fm.removeItem(at: url) }
    } catch {
      let reason =
        original is CancellationError
        ? String(localized: "The copy was cancelled.")
        : (original as NSError).localizedDescription
      let paths = made.map(\.path).joined(separator: ", ")
      throw NSError(
        domain: NSCocoaErrorDomain, code: CocoaError.fileWriteUnknown.rawValue,
        userInfo: [
          NSLocalizedDescriptionKey: String(
            localized: "\(reason) A partial copy could not be removed: \(paths)"),
          NSUnderlyingErrorKey: original,
        ])
    }
    throw original
  }
}

/// Every entry a move to another volume copied, fingerprinted just before
/// it was read, a folder before what is inside it.
struct CopiedEntries {
  struct Entry {
    let url: URL
    let fingerprint: FSIdentity.Fingerprint
    /// Where its copy went.
    let copy: URL
  }

  /// What removing the originals left in place.
  struct Leftovers {
    /// Something was edited, added or replaced after it was read.
    var changed = false
    /// Why the first entry that could not be removed stayed.
    var failure: String?
    /// Files kept because their copy is missing or of another size.
    var unmatched = 0
  }

  private(set) var entries: [Entry] = []
  /// A pipe, a socket or a device was passed over: it stays in the original.
  var leftOutSpecialFile = false

  /// A package is copied whole in one call, so everything inside it is
  /// fingerprinted here, before that call reads it. Links inside are
  /// recorded as links, never followed.
  mutating func note(_ url: URL, isPackage: Bool, copy: URL) throws {
    add(url, copy: copy)
    guard isPackage, let walk = FileManager.default.enumerator(atPath: url.path) else { return }
    for case let relative as String in walk {
      try Task.checkCancellation()
      add(url.appendingPathComponent(relative), copy: copy.appendingPathComponent(relative))
    }
  }

  /// The copy was made under one name and renamed whole to another.
  mutating func copyMoved(from old: URL, to new: URL) {
    entries = entries.map { entry in
      guard let path = FSIdentity.path(entry.copy.path, movedFrom: old.path, to: new.path) else {
        return entry
      }
      return Entry(
        url: entry.url, fingerprint: entry.fingerprint,
        copy: URL(fileURLWithPath: path, isDirectory: entry.copy.hasDirectoryPath))
    }
  }

  /// An entry that is already gone is not recorded: there is nothing of it to remove.
  private mutating func add(_ url: URL, copy: URL) {
    guard let fingerprint = FSIdentity.Fingerprint.of(url) else { return }
    entries.append(Entry(url: url, fingerprint: fingerprint, copy: copy))
  }

  /// Bottom up: a folder goes once everything inside it went, so a folder
  /// holding something that stays stays too. Only `unlink` and `rmdir`:
  /// neither can take a whole tree, whatever took an entry's place.
  func removeOriginals() -> Leftovers {
    var leftovers = Leftovers()
    for entry in entries.reversed() {
      if entry.fingerprint.isDirectory {
        Self.removeFolder(entry, &leftovers)
      } else {
        Self.removeFile(entry, &leftovers)
      }
    }
    return leftovers
  }

  /// A file or link, only with the size and date it had when it was read,
  /// and only while its copy is there with that size: a disk can fail
  /// quietly, and this is the last moment the original can be kept.
  private static func removeFile(_ entry: Entry, _ leftovers: inout Leftovers) {
    guard let current = FSIdentity.Fingerprint.of(entry.url) else { return }  // removed meanwhile
    guard entry.fingerprint.matches(current) else {
      leftovers.changed = true
      return
    }
    // Passed over by the copy and reported then: it stays, with its folders.
    guard !SpecialFile.isSpecial(entry.url) else { return }
    guard copyMatches(entry) else {
      leftovers.unmatched += 1
      return
    }
    if unlink(entry.url.path) != 0 { leftovers.fail(errno, entry.url) }
  }

  /// One `lstat` of the copy: no bytes are read again, so the check costs
  /// next to nothing beside the copy itself, even for many small files.
  private static func copyMatches(_ entry: Entry) -> Bool {
    guard let copy = FSIdentity.Fingerprint.of(entry.copy) else { return false }
    return !copy.isDirectory && copy.size == entry.fingerprint.size
  }

  /// A folder, only if it is still the same one and empty now. The system
  /// may have dropped its bookkeeping files in it meanwhile; those go too.
  private static func removeFolder(_ entry: Entry, _ leftovers: inout Leftovers) {
    guard let current = FSIdentity.Fingerprint.of(entry.url) else { return }
    guard entry.fingerprint.isSameEntry(as: current) else {
      leftovers.changed = true
      return
    }
    if rmdir(entry.url.path) == 0 { return }
    let code = errno
    guard code == ENOTEMPTY || code == EEXIST else {
      leftovers.fail(code, entry.url)
      return
    }
    if removeShellNoise(in: entry.url), rmdir(entry.url.path) == 0 { return }
    // Held by an entry kept above, or by one that appeared: a failure
    // already explains the first, so only the second counts as a change.
    if leftovers.failure == nil { leftovers.changed = true }
  }

  /// True when the folder held nothing but `shellNoise` and that is gone now.
  private static func removeShellNoise(in folder: URL) -> Bool {
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path),
      names.allSatisfy(OperationEngine.shellNoise.contains)
    else { return false }
    return names.allSatisfy { name in unlink(folder.appendingPathComponent(name).path) == 0 }
  }
}

extension CopiedEntries.Leftovers {
  fileprivate mutating func fail(_ code: Int32, _ url: URL) {
    guard failure == nil else { return }
    failure = (FileCopier.posixError(code, url) as NSError).localizedDescription
  }
}
