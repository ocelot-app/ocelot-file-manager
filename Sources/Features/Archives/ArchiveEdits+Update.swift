import Foundation

/// One changed copy, from the question to the archive (or to a file beside it).
extension ArchiveEdits {
  func resolve(_ key: String) async {
    let store = store
    let found = await Self.offMain { store.record(forKey: key).map { ($0, store.state(of: $0)) } }
    guard let (record, state) = found, case .changed(let stamp?) = state, !record.declined
    else { return }
    if !updatesWithoutAsking.contains(key) {
      let readiness: ArchiveUpdater.Readiness
      do {
        readiness = try await self.readiness(for: record)
      } catch {
        await offerToSave(record, stamp: stamp, because: error)
        return
      }
      let question = UpdateQuestion(
        name: record.name, archiveName: record.archiveFile.lastPathComponent,
        breaksSignature: readiness.breaksSignature)
      guard await prompts.update(question) else {
        await decline(record, stamp: stamp)
        return
      }
      updatesWithoutAsking.insert(key)
    }
    await update(record)
  }

  /// The archive's volume must answer first: a share that hangs would hold
  /// every later question behind this one. The archive's listing is read
  /// only after that, however long it takes.
  private func readiness(for record: Record) async throws -> ArchiveUpdater.Readiness {
    let archive = record.archiveFile
    let probe = probe
    try await NetworkIO.run(timeout: probeTimeout, path: archive.path) { try probe(archive) }
    let updater = updater
    return try await Self.offMain {
      try updater.readiness(
        archive: archive, entryPath: record.entryPath, expected: record.entry)
    }
  }

  private func update(_ record: Record) async {
    let store = store
    let key = record.key
    let snapshot: (file: URL, stamp: Stamp)
    do {
      snapshot = try await Self.offMain { try store.snapshot(of: record) }
    } catch {
      // Still being written, or gone: the next look finds what is there then.
      return
    }
    let request = ArchiveUpdater.Request(
      archive: record.archiveFile, entryPath: record.entryPath, expected: record.entry,
      file: snapshot.file)
    let updater = updater
    let result = await run(key, title: Self.updatingTitle(record)) { report in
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
    guard await prompts.save(question) else {
      await decline(record, stamp: stamp)
      return
    }
    var folder: URL? = record.archiveFile.deletingLastPathComponent()
    while let target = folder {
      do {
        let saved = try await save(record, into: target)
        notify?(Self.savedText(saved))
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
  private func save(_ record: Record, into folder: URL) async throws -> URL {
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
      try store.settle(record, at: snapshot.stamp, entry: nil)
      return saved
    }
  }
}
