import Foundation

/// One changed copy, from the question to the archive (or to a file beside it).
extension ArchiveEdits {
  func resolve(_ key: String) async {
    let store = store
    let found = await Self.offMain { store.record(forKey: key).map { ($0, store.state(of: $0)) } }
    guard let (record, state) = found, case .changed(let stamp?) = state, !record.declined
    else { return }
    do {
      try await probeArchive(of: record)
      if await settleWhenHeld(record, at: stamp) { return }
      if !updatesWithoutAsking.contains(key) {
        try await checkIsUpdatable(record)
        guard await userWantsUpdate(record, stamp: stamp) else { return }
      }
    } catch {
      await offerToSave(record, stamp: stamp, because: error)
      return
    }
    // Asked for hours, perhaps: the app may be quitting by now.
    guard !isRetired else { return }
    await update(record, stamp: stamp)
  }

  private func userWantsUpdate(_ record: Record, stamp: Stamp) async -> Bool {
    let question = UpdateQuestion(
      name: record.name, archiveName: record.archiveFile.lastPathComponent)
    switch await prompts.update(question) {
    case .confirmed:
      updatesWithoutAsking.insert(record.key)
      return true
    case .refused:
      await decline(record, stamp: stamp)
      return false
    case .none:
      leftForLater[record.key] = stamp
      return false
    }
  }

  /// The archive's volume must answer first: a share that hangs would hold
  /// every later question behind this one, and an update the operations.
  private func probeArchive(of record: Record) async throws {
    let archive = record.archiveFile
    let probe = probe
    try await NetworkIO.run(timeout: probeTimeout, path: archive.path) { try probe(archive) }
  }

  private func checkIsUpdatable(_ record: Record) async throws {
    let updater = updater
    try await Self.offMain {
      try updater.checkIsUpdatable(
        archive: record.archiveFile, entryPath: record.entryPath, expected: record.entry)
    }
  }

  /// True when the archive holds these bytes already, so there is nothing
  /// to ask: the app wrote the file without a change, or Ocelot ended
  /// between an update and the note about it. False when that cannot be
  /// told: a question too many is better than a save nobody hears of.
  private func settleWhenHeld(_ record: Record, at stamp: Stamp) async -> Bool {
    let store = store
    let updater = updater
    return await Self.offMain {
      let held = try? updater.entryHolding(
        store.fileURL(for: record), archive: record.archiveFile, entryPath: record.entryPath)
      // Saved again while it was compared: the next look decides.
      guard let held, store.state(of: record) == .changed(stamp) else { return false }
      return (try? store.settle(record, at: stamp, entry: held)) != nil
    }
  }

  private func update(_ record: Record, stamp: Stamp) async {
    isUpdating = true
    defer { isUpdating = false }
    let store = store
    let key = record.key
    let snapshot: (file: URL, stamp: Stamp)
    do {
      snapshot = try await Self.offMain { try store.snapshot(of: record) }
    } catch is ArchiveEditStore.Failure {
      // Still being written, or gone: the next look finds what is there then.
      return
    } catch {
      // Tried again with the next save: an endless retry would say nothing.
      leftForLater[key] = stamp
      notify?(Self.notUpdatedText(record, because: error))
      return
    }
    let request = ArchiveUpdater.Request(
      archive: record.archiveFile, entryPath: record.entryPath, expected: record.entry,
      file: snapshot.file)
    let updater = updater
    let result = await run(title: Self.updatingTitle(record)) { report in
      try updater.update(request, progress: report)
    }
    await Self.offMain { store.removeSnapshot(of: record) }
    switch result {
    case nil:
      leftForLater[key] = snapshot.stamp
    case .success(let mark):
      do {
        try await Self.offMain { try store.settle(record, at: snapshot.stamp, entry: mark) }
      } catch {
        // The archive has the save; only the note about it could not be written.
        leftForLater[key] = snapshot.stamp
      }
      notify?(Self.updatedText(record))
      archiveChanged?(record.archiveFile)
    case .failure(let error):
      // The next save asks again: what was true for "Update" no longer is.
      updatesWithoutAsking.remove(key)
      isUpdating = false  // only a question follows
      await offerToSave(record, stamp: snapshot.stamp, because: error)
    }
  }

  private func decline(_ record: Record, stamp: Stamp) async {
    let store = store
    do {
      try await Self.offMain { try store.decline(record) }
    } catch {
      leftForLater[record.key] = stamp
    }
  }

  // MARK: Saving beside the archive

  /// The archive cannot take the file: the user may keep the changes in a
  /// file of their own, in the archive's folder or, when that fails, in a
  /// folder they choose. Without a folder the copy stays for the next launch.
  private func offerToSave(_ record: Record, stamp: Stamp, because error: Error) async {
    let question = SaveQuestion(
      name: record.name, archiveName: record.archiveFile.lastPathComponent,
      reason: ErrorText.message(for: error))
    switch await prompts.save(question) {
    case .confirmed: break
    case .refused:
      await decline(record, stamp: stamp)
      return
    case .none:
      leftForLater[record.key] = stamp
      return
    }
    var folder: URL? = record.archiveFile.deletingLastPathComponent()
    while let target = folder {
      do {
        let saved = try await save(record, into: target)
        // The file is safe; a note that was not written means one more question.
        if !saved.isSettled { leftForLater[record.key] = stamp }
        notify?(Self.savedText(saved.file))
        return
      } catch is ArchiveEditStore.Failure {
        // The copy changed under the save: the next look asks about what it is then.
        return
      } catch {
        folder = await prompts.chooseFolder(Self.chooseFolderText(record, failed: target))
      }
    }
    leftForLater[record.key] = stamp
  }

  /// Copies one whole save of the file into `folder` under a free name,
  /// and settles that save.
  private func save(_ record: Record, into folder: URL) async throws -> (
    file: URL, isSettled: Bool
  ) {
    let store = store
    // A folder on a share that hangs is as good as one that cannot be written.
    try await NetworkIO.run(timeout: probeTimeout, path: folder.path) {
      guard access(folder.path, W_OK) == 0 else {
        throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: folder.path])
      }
    }
    return try await Self.offMain {
      let snapshot = try store.snapshot(of: record)
      defer { store.removeSnapshot(of: record) }
      let saved = try ArchiveUpdater.saveCopy(of: snapshot.file, named: record.name, in: folder)
      let isSettled = (try? store.settle(record, at: snapshot.stamp, entry: nil)) != nil
      return (saved, isSettled)
    }
  }
}
