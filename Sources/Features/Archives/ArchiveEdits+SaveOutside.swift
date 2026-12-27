import Foundation

/// A changed copy whose archive cannot take it: the user may keep the
/// changes in a file of their own, in the archive's folder or, when that
/// fails, in a folder they choose.
extension ArchiveEdits {
  func saveOutside(_ record: Record, because error: Error) async {
    if await saveIntoEarlierFile(record) { return }
    let question = SaveQuestion(
      name: record.name, archiveName: record.archiveFile.lastPathComponent,
      reason: ErrorText.message(for: error))
    let isWanted = await questions.run {
      guard let stamp = await stamp(ofChanged: record) else { return false }
      switch await prompts.save(question) {
      case .confirmed: return true
      case .refused: await decline(record, stamp: stamp)
      case .none: leaveUnanswered(record, stamp: stamp)
      }
      return false
    }
    if isWanted { await saveInChosenFolder(record) }
  }

  /// Without a folder the copy stays as it is, and the next launch asks.
  private func saveInChosenFolder(_ record: Record) async {
    var folder: URL? = record.archiveFile.deletingLastPathComponent()
    while let target = folder {
      do {
        try await checkIsWritable(target)
        try await save(record) {
          try ArchiveUpdater.saveCopy(of: $0, named: record.name, in: target)
        }
        return
      } catch is ArchiveEditStore.Failure {
        // The copy changed under the save: the next look asks about what it is then.
        return
      } catch is CancellationError {
        return
      } catch {
        let reason = Self.chooseFolderText(record, failed: target)
        folder = await questions.run { isRetired ? nil : await prompts.chooseFolder(reason) }
      }
    }
    if let stamp = await stamp(ofChanged: record) { leaveUnanswered(record, stamp: stamp) }
  }

  /// After "Save", later saves of the same copy go into the file made then,
  /// as they go into an archive after "Update": a question and another
  /// numbered file for every save would be of no use to anybody. False when
  /// there is no such file, or it is no longer as Ocelot left it.
  private func saveIntoEarlierFile(_ record: Record) async -> Bool {
    guard let earlier = savedOutside[record.key] else { return false }
    do {
      try await checkIsWritable(earlier.file.deletingLastPathComponent())
      return try await save(record) { try ArchiveUpdater.replace(earlier, with: $0) }
    } catch is ArchiveEditStore.Failure {
      return true  // still being written: the next look decides
    } catch is CancellationError {
      return true
    } catch {
      return false
    }
  }

  /// A folder on a share that hangs is as good as one that cannot be written.
  private func checkIsWritable(_ folder: URL) async throws {
    try await NetworkIO.run(timeout: probeTimeout, path: folder.path) {
      guard access(folder.path, W_OK) == 0 else {
        throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: folder.path])
      }
    }
  }

  /// Hands one whole save of the copy to `write`, settles that save and
  /// tells the user. False when `write` declined.
  @discardableResult
  private func save(
    _ record: Record, _ write: @escaping @Sendable (URL) throws -> ArchiveUpdater.SavedCopy?
  ) async throws -> Bool {
    writing += 1
    defer { writing -= 1 }
    let store = store
    let outcome: (saved: ArchiveUpdater.SavedCopy, stamp: Stamp, isSettled: Bool)? =
      try await Self.offMain {
        let snapshot = try store.snapshot(of: record)
        defer { store.removeSnapshot(of: record) }
        // Opened from the archive anew: the snapshot is of that other copy.
        guard store.record(forKey: record.key) == record else {
          throw ArchiveEditStore.Failure.stillChanging(record.name)
        }
        guard let saved = try write(snapshot.file) else { return nil }
        let isSettled = (try? store.settle(record, at: snapshot.stamp, entry: nil)) != nil
        return (saved, snapshot.stamp, isSettled)
      }
    guard let outcome else { return false }
    savedOutside[record.key] = outcome.saved
    // The file is safe; a note that was not written means one more question.
    if !outcome.isSettled { leftForLater[record.key] = outcome.stamp }
    notify?(Self.savedText(outcome.saved.file))
    return true
  }
}
