import Foundation

/// One changed copy, from the question to the archive.
extension ArchiveEdits {
  /// The record and the save it is about, when that is still owed an answer.
  /// Read again after every wait: a question can stay open for hours, and
  /// the file may have been saved or opened anew meanwhile.
  private func changed(_ key: String) async -> (record: Record, stamp: Stamp)? {
    guard !isRetired else { return nil }
    let store = store
    let found = await Self.offMain { store.record(forKey: key).map { ($0, store.state(of: $0)) } }
    guard !isRetired, let (record, state) = found, case .changed(let stamp?) = state,
      !record.isDeclined(stamp)
    else { return nil }
    return (record, stamp)
  }

  /// The save of `record` as it is now; nil when the record is another one
  /// by now, which the look after this one deals with.
  func stamp(ofChanged record: Record) async -> Stamp? {
    guard let now = await changed(record.key), now.record == record else { return nil }
    return now.stamp
  }

  func resolve(_ key: String) async {
    guard let (record, stamp) = await changed(key) else { return }
    do {
      try await probeArchive(of: record)
      if try await settleWhenHeld(record, at: stamp) { return }
      if !updatesWithoutAsking.contains(key) {
        try await checkIsUpdatable(record)
        guard await userWantsUpdate(record) else { return }
      }
    } catch is CancellationError {
      return  // Ocelot quits: the next launch asks
    } catch {
      await saveOutside(record, because: error)
      return
    }
    if let failure = await updates.run({ await update(key) }) {
      await saveOutside(failure.record, because: failure.error)
    }
  }

  private func userWantsUpdate(_ record: Record) async -> Bool {
    let question = UpdateQuestion(
      name: record.name, archiveName: record.archiveFile.lastPathComponent)
    return await questions.run {
      guard let stamp = await stamp(ofChanged: record) else { return false }
      switch await prompts.update(question) {
      case .confirmed:
        updatesWithoutAsking.insert(record.key)
        return true
      case .refused:
        await decline(record, stamp: stamp)
        return false
      case .none:
        leaveUnanswered(record, stamp: stamp)
        return false
      }
    }
  }

  func leaveUnanswered(_ record: Record, stamp: Stamp) {
    leftForLater[record.key] = stamp
    unanswered.insert(record.key)
  }

  /// The archive's volume must answer first, before anything is read.
  private func probeArchive(of record: Record) async throws {
    let archive = record.archiveFile
    let probe = probe
    try await NetworkIO.run(timeout: probeTimeout, path: archive.path) { try probe(archive) }
  }

  private func checkIsUpdatable(_ record: Record) async throws {
    let updater = updater
    try await NetworkIO.run(timeout: readTimeout, path: record.archive) {
      try updater.checkIsUpdatable(
        archive: record.archiveFile, entryPath: record.entryPath, expected: record.entry)
    }
  }

  /// True when the archive holds these bytes already, so there is nothing
  /// to ask: the app wrote the file without a change, or Ocelot ended
  /// between an update and the note about it. False when that cannot be
  /// told: a question too many is better than a save nobody hears of.
  private func settleWhenHeld(_ record: Record, at stamp: Stamp) async throws -> Bool {
    let store = store
    let updater = updater
    return try await NetworkIO.run(timeout: readTimeout, path: record.archive) {
      let held = try? updater.entryHolding(
        store.fileURL(for: record), archive: record.archiveFile, entryPath: record.entryPath)
      // Saved again while it was compared: the next look decides.
      guard let held, store.state(of: record) == .changed(stamp) else { return false }
      return (try? store.settle(record, at: stamp, entry: held)) != nil
    }
  }

  /// Why the archive did not take the file; nil when it did, or when a
  /// later look decides.
  private func update(_ key: String) async -> (record: Record, error: Error)? {
    guard let (record, stamp) = await changed(key) else { return nil }
    writing += 1
    defer { writing -= 1 }
    let store = store
    let snapshot: (file: URL, stamp: Stamp)
    do {
      snapshot = try await Self.offMain { try store.snapshot(of: record) }
    } catch is ArchiveEditStore.Failure {
      // Still being written, or gone: the next look finds what is there then.
      return nil
    } catch {
      // Tried again with the next save: an endless retry would say nothing.
      leftForLater[key] = stamp
      notify?(Self.notUpdatedText(record, because: error))
      return nil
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
      return nil
    case .success(let mark):
      do {
        try await Self.offMain { try store.settle(record, at: snapshot.stamp, entry: mark) }
      } catch {
        // The archive has the save; only the note about it could not be written.
        leftForLater[key] = snapshot.stamp
      }
      notify?(Self.updatedText(record))
      archiveChanged?(record.archiveFile)
      return nil
    case .failure(let error):
      // The next save asks again: what was true for "Update" no longer is.
      updatesWithoutAsking.remove(key)
      return (record, error)
    }
  }

  /// The answer is about the save the question was put about. Later ones
  /// are kept, and asked about at the next Open or launch, not at once: an
  /// app that saves by itself would bring the question up again and again.
  func decline(_ record: Record, stamp: Stamp) async {
    let store = store
    silenced.insert(record.key)
    do {
      try await Self.offMain { try store.decline(record, at: stamp) }
    } catch {
      leftForLater[record.key] = stamp
    }
  }
}
