import Foundation

/// Transfers that touch a server. Within one server its provider
/// copies or moves; onto a server local items are uploaded; off a server
/// items are downloaded into the temp folder and then copied into place by
/// the OperationCenter, so conflicts, progress and Undo work as for any
/// local paste. A server has no Trash: uploads and server-side copies are
/// not undoable, and a move off a server copies and leaves the originals.
extension PaneModel {
  func transferWithServer(_ sources: [URL], kind: OperationKind, into destination: URL) async
    -> CompletedRecord?
  {
    guard !sources.isEmpty, !operations.isRunning else { return nil }
    if RemoteURL.isRemote(destination) {
      if sources.allSatisfy({ Self.sameServer($0, destination) }) {
        await transferOnServer(sources, kind: kind, into: destination)
        return nil
      }
      guard !sources.contains(where: RemoteURL.isRemote) else {
        alertMessage = String(
          localized:
            "Items cannot be copied from one server to another directly. Copy them to this Mac first."
        )
        return nil
      }
      await upload(sources, into: destination)
      return nil
    }
    let locals: LocalFiles
    do {
      // After a protected entry's password prompt, Submit runs the whole transfer again.
      let again = { [weak self] in
        Task { _ = await self?.transferWithServer(sources, kind: kind, into: destination) }
        return
      }
      guard let resolved = try await localFiles(for: sources, retry: again) else { return nil }
      locals = resolved
    } catch {
      alertMessage = String(localized: "Download failed: \(ErrorText.message(for: error))")
      return nil
    }
    // Downloads are copied into place and then removed, so Undo sends what
    // landed to the Trash like any copy. Moved, Undo would put it back into
    // the temporary folder, which is emptied after a day. Local items keep
    // the asked kind.
    let onlyDownloads = sources.allSatisfy(RemoteURL.isRemote)
    let record = await transfer(
      locals.urls, kind: onlyDownloads ? .copy : kind, into: destination)
    if onlyDownloads {
      let downloads = locals.urls
      await Task.detached(priority: .utility) { RemoteCache().discard(downloads) }.value
    }
    // Said once the items are in place: a cancelled or failed paste has its own message.
    if record != nil { window?.postRenamedDownloads(locals.renamed) }
    return record
  }

  static func sameServer(_ a: URL, _ b: URL) -> Bool {
    RemoteURL.isRemote(a) && RemoteURL.isRemote(b) && a.scheme == b.scheme && a.host == b.host
      && a.port == b.port
  }

  private func transferOnServer(_ sources: [URL], kind: OperationKind, into destination: URL) async
  {
    await performMutation(title: kind.title) {
      let provider = try self.providers.require(destination)
      let landed: [URL]
      switch kind {
      case .copy:
        landed = try await provider.copy(sources, into: destination)
      case .move:
        let records = try await provider.move(sources, into: destination)
        if !records.isEmpty { self.undo.register(.move(records)) }
        self.clipboard.didMove(records.map(\.from))
        landed = records.map(\.to)
      }
      self.operations.onDidChange?(
        Set(sources.map { $0.deletingLastPathComponent() } + [destination]))
      if self.currentURL == destination {
        await self.reloadAndWait()
        if !landed.isEmpty { self.selection = Set(landed.map(\.path)) }
      }
    }
  }

  /// Local items (archive entries extracted first) onto the server, one job
  /// with progress and Cancel in the status bar.
  private func upload(_ sources: [URL], into destination: URL) async {
    let locals: [URL]
    do {
      let again = { [weak self] in
        Task { await self?.upload(sources, into: destination) }
        return
      }
      guard let resolved = try await localURLs(for: sources, retry: again) else { return }
      locals = resolved
    } catch {
      alertMessage = String(localized: "Copy failed: \(ErrorText.message(for: error))")
      return
    }
    let providers = self.providers
    let landed = await operations.runJob(title: "Uploading", total: locals.count) { report in
      let provider = try providers.require(destination)
      var landed: [URL] = []
      for (index, source) in locals.enumerated() {
        try Task.checkCancellation()
        report(index, source.lastPathComponent)
        landed.append(try await provider.upload(source, into: destination) { _, _ in })
      }
      return landed
    }
    operations.jobChangedFiles(in: [destination])
    if currentURL == destination {
      await reloadAndWait()
      if let landed, !landed.isEmpty { selection = Set(landed.map(\.path)) }
    }
  }
}
