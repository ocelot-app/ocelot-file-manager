import Foundation

/// One upload of a changed copy: what must hold on the server first, and
/// what the copy's record says afterwards.
extension RemoteEdits {
  /// Nil when the changes are on the server; the server's version when it
  /// is not the one they may replace (nothing was sent).
  func send(
    _ item: Item, after status: Status, to provider: any RemoteEditingProvider
  ) async throws -> RemoteVersion? {
    let store = store
    let remote = item.remote
    guard let record = await Self.offMain({ store.record(forKey: item.id) }) else {
      throw RemoteEditStore.Failure.notAFile(item.name)
    }
    let condition: RemoteWriteCondition
    switch try await permission(for: record, after: status, from: provider) {
    case .refused(let current): return current
    case .granted(let granted): condition = granted
    }
    let (stamp, etag) = try await withSnapshot(of: record) { file, stamp in
      (stamp, try await provider.store(file, at: remote, when: condition))
    }
    var updated = record
    updated.baseline = stamp
    if let version = try await versionSent(stamp, etag: etag, to: remote, at: provider) {
      updated.server = version
    }
    try await Self.offMain { [updated] in try store.save(updated) }
    return nil
  }

  private enum Permission {
    case granted(RemoteWriteCondition)
    /// The version on the server is not one the user agreed to replace.
    case refused(RemoteVersion)
  }

  /// The server's file is looked at before every upload, whatever was shown
  /// earlier: not every server checks the condition sent with a write, and a
  /// question may have been on screen for hours.
  private func permission(
    for record: RemoteEditStore.Record, after status: Status,
    from provider: any RemoteEditingProvider
  ) async throws -> Permission {
    if status == .gone {
      do {
        return .refused(try await provider.version(of: record.remote))
      } catch RemoteError.notFound {
        return .granted(.absent)
      }
    }
    // After a conflict the user's word is about the version they were shown.
    var expected = record.server
    if case .conflict(let shown) = status { expected = shown }
    let current = try await provider.version(of: record.remote)
    return current.differs(from: expected) ? .refused(current) : .granted(.unchanged(current))
  }

  /// What the server holds after an upload, as the copy's new origin. The
  /// ETag the write itself answered with is certainly this upload's; one
  /// read later may belong to a write somebody made in between, and with
  /// that as the origin the next upload would replace it unasked. Nil when
  /// the server tells nothing: the record keeps the old version, so the
  /// next upload asks.
  private func versionSent(
    _ sent: RemoteEditStore.Stamp, etag: String?, to remote: URL,
    at provider: any RemoteEditingProvider
  ) async throws -> RemoteVersion? {
    let after = try? await provider.version(of: remote)
    if let etag {
      let own = RemoteVersion(etag: etag, size: sent.size)
      if after?.differs(from: own) ?? true { return own }
    }
    // Another size is someone else's write, or a cut-short upload.
    if let size = after?.size, size != sent.size {
      throw Failure.sizeDiffers(RemoteEditStore.fileName(for: remote))
    }
    return after
  }

  /// Runs `body` on a snapshot of the copy, and removes the snapshot before
  /// returning, whatever `body` did. The removal is awaited: the next upload
  /// of the file (Try Again) takes its snapshot at the same path, and a
  /// removal that came late would take that one away while it is sent.
  func withSnapshot<T>(
    of record: RemoteEditStore.Record,
    _ body: (_ file: URL, _ stamp: RemoteEditStore.Stamp) async throws -> T
  ) async throws -> T {
    let store = store
    let snapshot = try await Self.offMain { try store.snapshot(of: record) }
    do {
      let result = try await body(snapshot.file, snapshot.stamp)
      await Self.offMain { store.removeSnapshot(of: record) }
      return result
    } catch {
      await Self.offMain { store.removeSnapshot(of: record) }
      throw error
    }
  }
}
