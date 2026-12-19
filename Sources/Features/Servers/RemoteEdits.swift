import Foundation
import Observation

/// Files opened from a server in another app. Opening downloads a copy;
/// when the app saves it, the copy is listed here until its changes are on
/// the server: uploaded on the user's word (or by itself, when they chose
/// that), and only after checking that nobody else wrote the server's file
/// meanwhile. A changed copy is never replaced or deleted without the user.
@MainActor
@Observable
final class RemoteEdits {
  struct Item: Identifiable, Equatable {
    let remote: URL
    let local: URL
    var status: Status

    var id: String { remote.absoluteString }
    var name: String { RemoteEditStore.fileName(for: remote) }
  }

  enum Status: Equatable {
    /// Saved since it came down; nothing was sent yet.
    case changed
    case uploading
    /// The server's file is no longer the version the copy was made from;
    /// the value is the version found there now.
    case conflict(RemoteVersion)
    /// The file is no longer on the server.
    case gone
    case failed(String)
  }

  struct Timing: Sendable {
    /// How long a changed copy must stay as it is before it counts as
    /// saved: an app may write a file in several steps, and autosave may
    /// write it again a moment later.
    var settle: Duration

    static let standard = Timing(settle: .seconds(2))
    /// Tests wait for the state, not for the clock.
    static let fast = Timing(settle: .milliseconds(20))
  }

  private(set) var items: [Item] = []

  @ObservationIgnored let store: RemoteEditStore
  @ObservationIgnored private let resolve: (URL) -> (any RemoteEditingProvider)?
  @ObservationIgnored private let uploadsWithoutAsking: () -> Bool
  @ObservationIgnored var timing = Timing.standard
  /// Brings the list in front of the user (the app opens its window).
  @ObservationIgnored var present: (() -> Void)?
  /// Tells the user something that needs no answer.
  @ObservationIgnored var notify: ((String) -> Void)?
  /// Whatever watches the store's folder lives as long as this does.
  @ObservationIgnored var watch: AnyObject?

  /// A changed copy as it was last seen, and since when: it is listed once
  /// it has stayed that way for `timing.settle`.
  private struct Sighting {
    let stamp: RemoteEditStore.Stamp?
    let since: ContinuousClock.Instant
    var listed: Bool
  }

  @ObservationIgnored private var sightings: [String: Sighting] = [:]
  @ObservationIgnored private var opening: [String: Task<URL, Error>] = [:]
  @ObservationIgnored private var recheck: Task<Void, Never>?
  /// The launch cleanup. An open waits for it: a copy that is just being
  /// made has no record yet, and the cleanup would take it for a leftover.
  @ObservationIgnored private var cleanup: Task<Void, Never>?

  init(
    store: RemoteEditStore = RemoteEditStore(),
    resolve: @escaping (URL) -> (any RemoteEditingProvider)?,
    uploadsWithoutAsking: @escaping () -> Bool = { AppSettings.uploadsServerChanges }
  ) {
    self.store = store
    self.resolve = resolve
    self.uploadsWithoutAsking = uploadsWithoutAsking
  }

  /// True when files of `remote`'s server can be opened this way.
  func handles(_ remote: URL) -> Bool { resolve(remote) != nil }

  /// Launch: old unchanged copies go, and copies changed while the app was
  /// not running (or never uploaded) are listed at once.
  func start() async {
    await cleanedUp()
    await check(settled: true)
  }

  /// Runs the cleanup once, whoever asks first.
  private func cleanedUp() async {
    if cleanup == nil {
      cleanup = Task.detached(priority: .userInitiated) { [store] in store.sweep() }
    }
    await cleanup?.value
  }

  func retire() {
    recheck?.cancel()
    recheck = nil
  }

  // MARK: Opening

  /// A real file for `remote` to hand to another app. A copy that holds
  /// changes is handed out as it is, never downloaded over; an unchanged one
  /// is reused while the server still has the version it was made from.
  /// Two requests for one file share one download.
  func localCopy(of remote: URL) async throws -> URL {
    let key = remote.absoluteString
    if let running = opening[key] { return try await running.value }
    let task = Task { try await self.prepare(remote) }
    opening[key] = task
    defer { opening[key] = nil }
    return try await task.value
  }

  private func prepare(_ remote: URL) async throws -> URL {
    guard let provider = resolve(remote) else {
      throw FileSystemError.noProvider(scheme: remote.scheme ?? "")
    }
    await cleanedUp()
    let store = store
    let local = store.fileURL(for: remote)
    let known = await Self.offMain { store.record(for: remote).map { ($0, store.state(of: $0)) } }
    if let (record, state) = known {
      switch state {
      case .changed(let stamp):
        list(record, stamp: stamp)
        // Opening it again is the moment to say the server lacks these changes.
        if !uploadsWithoutAsking() { present?() }
        return local
      case .unchanged:
        let current = try await provider.version(of: remote)
        if !current.tellsNothing, !current.differs(from: record.server) {
          var reopened = record
          reopened.opened = Date()
          await Self.offMain { [reopened] in try? store.save(reopened) }
          return local
        }
        return try await download(remote, version: current, from: provider)
      case .missing: break
      }
    }
    let version = try await provider.version(of: remote)
    return try await download(remote, version: version, from: provider)
  }

  /// The version is read before the download: a file written between the
  /// two is then newer than its record says, which a later upload reports
  /// as changed on the server. The other order would hide that write.
  private func download(
    _ remote: URL, version: RemoteVersion, from provider: any RemoteEditingProvider
  ) async throws -> URL {
    let copy = try await provider.localCopy(remote)
    let store = store
    try await Self.offMain { _ = try store.adopt(copy.url, of: remote, version: version) }
    return store.fileURL(for: remote)
  }

  // MARK: Watching

  /// Looks at every copy again. Called when something was written under the
  /// store's folder, when the app comes forward, and after an upload.
  func check(settled: Bool = false) async {
    let store = store
    let found = await Self.offMain { store.records().map { ($0, store.state(of: $0)) } }
    let now = ContinuousClock.now
    var waiting = false
    for (record, state) in found {
      let key = record.remote.absoluteString
      guard case .changed(let stamp) = state else {
        sightings[key] = nil
        items.removeAll { $0.id == key && $0.status != .uploading }
        continue
      }
      if let seen = sightings[key], seen.stamp == stamp {
        if seen.listed { continue }
        if settled || now - seen.since >= timing.settle {
          list(record, stamp: stamp)
        } else {
          waiting = true
        }
      } else if settled {
        list(record, stamp: stamp)
      } else {
        sightings[key] = Sighting(stamp: stamp, since: now, listed: false)
        waiting = true
      }
    }
    let live = Set(found.map(\.0.remote.absoluteString))
    items.removeAll { !live.contains($0.id) && $0.status != .uploading }
    if waiting { scheduleRecheck() }
  }

  private func scheduleRecheck() {
    recheck?.cancel()
    recheck = Task { [weak self, settle = timing.settle] in
      try? await Task.sleep(for: settle)
      guard !Task.isCancelled else { return }
      await self?.check()
    }
  }

  /// Puts a changed copy on the list (a new save of a listed one starts
  /// over as "changed"), then uploads it or asks.
  private func list(_ record: RemoteEditStore.Record, stamp: RemoteEditStore.Stamp?) {
    let key = record.remote.absoluteString
    let known = sightings[key]
    sightings[key] = Sighting(stamp: stamp, since: known?.since ?? .now, listed: true)
    if let index = items.firstIndex(where: { $0.id == key }) {
      // The running upload looks again when it ends.
      guard items[index].status != .uploading else { return }
      if known?.listed == true, known?.stamp == stamp { return }
      items[index].status = .changed
    } else {
      items.append(
        Item(remote: record.remote, local: store.fileURL(for: record.remote), status: .changed))
    }
    if uploadsWithoutAsking() {
      Task { await self.upload(key) }
    } else {
      present?()
    }
  }

  // MARK: Uploading

  /// Sends the item's changes to the server, by what is known about it:
  /// a changed copy goes up only while the server's file is the version it
  /// was made from; after a conflict was shown, the user's word replaces
  /// the version they were shown and no later one; a file that is gone is
  /// created, never written over one that appeared.
  func upload(_ id: Item.ID) async {
    guard let item = items.first(where: { $0.id == id }), item.status != .uploading else { return }
    guard let provider = resolve(item.remote) else {
      setStatus(.failed(ErrorText.message(for: RemoteError.noServer(item.remote.host ?? ""))), id)
      return
    }
    let was = item.status
    setStatus(.uploading, id)
    do {
      if let found = try await send(item.remote, after: was, to: provider) {
        setStatus(.conflict(found), id)
        present?()
        return
      }
      finish(id)
      notify?(Self.uploadedText(item))
      await check()
    } catch RemoteError.notFound {
      setStatus(.gone, id)
      present?()
    } catch RemoteError.changedMeanwhile, RemoteError.exists {
      let current = try? await provider.version(of: item.remote)
      setStatus(.conflict(current ?? RemoteVersion()), id)
      present?()
    } catch {
      setStatus(.failed(ErrorText.message(for: error)), id)
      present?()
    }
  }

  /// Every listed copy that only waits for the user's word.
  func uploadAllChanged() async {
    for item in items where item.status == .changed { await upload(item.id) }
  }

  /// Nil when the changes are on the server; the server's version when it
  /// is not the one the copy was made from (nothing was sent).
  private func send(
    _ remote: URL, after status: Status, to provider: any RemoteEditingProvider
  ) async throws -> RemoteVersion? {
    let store = store
    guard let record = await Self.offMain({ store.record(for: remote) }) else {
      throw RemoteEditStore.Failure.notAFile(RemoteEditStore.fileName(for: remote))
    }
    let condition: RemoteWriteCondition
    switch status {
    case .conflict(let shown):
      // A conflict that came without the server's version (the request for
      // it failed): read it now, so that Replace still names what it replaces.
      let replaced = shown.tellsNothing ? try await provider.version(of: remote) : shown
      condition = .unchanged(replaced)
    case .gone: condition = .absent
    case .changed, .failed, .uploading:
      let current = try await provider.version(of: remote)
      if current.differs(from: record.server) { return current }
      condition = .unchanged(current)
    }
    let sent = try await withSnapshot(of: record) { file, stamp in
      try await provider.store(file, at: remote, when: condition)
      return stamp
    }
    // What the server holds now is the copy's new origin. An answer that
    // names another size is someone else's write (or a cut-short upload):
    // the record keeps the old version, so the next upload asks.
    let after = try? await provider.version(of: remote)
    if let size = after?.size, size != sent.size {
      throw Failure.sizeDiffers(RemoteEditStore.fileName(for: remote))
    }
    var updated = record
    updated.baseline = sent
    if let after { updated.server = after }
    try await Self.offMain { [updated] in try store.save(updated) }
    return nil
  }

  /// Runs `body` on a snapshot of the copy, and removes the snapshot before
  /// returning, whatever `body` did. The removal is awaited: the next upload
  /// of the file (Try Again) takes its snapshot at the same path, and a
  /// removal that came late would take that one away while it is sent.
  private func withSnapshot<T>(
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

  /// Leaves the server's file as it is and uploads the changes beside it
  /// under a free name: both versions are kept.
  func uploadAsCopy(_ id: Item.ID) async {
    guard let item = items.first(where: { $0.id == id }), item.status != .uploading,
      let provider = resolve(item.remote)
    else { return }
    setStatus(.uploading, id)
    let store = store
    do {
      guard let record = await Self.offMain({ store.record(for: item.remote) }) else {
        throw RemoteEditStore.Failure.notAFile(item.name)
      }
      let (landed, sent) = try await withSnapshot(of: record) { file, stamp in
        let landed = try await provider.upload(
          file, into: item.remote.deletingLastPathComponent(), progress: { _, _ in })
        return (landed, stamp)
      }
      // The changes are safe on the server; the copy's origin stays the
      // file it was opened from, so a later save asks again.
      var updated = record
      updated.baseline = sent
      try await Self.offMain { [updated] in try store.save(updated) }
      finish(id)
      notify?(Self.uploadedText(item, as: landed.lastPathComponent))
      await check()
    } catch {
      setStatus(.failed(ErrorText.message(for: error)), id)
    }
  }

  /// Gives the changes up: the copy goes to the Trash (where they can still
  /// be had back) and the next Open downloads the server's file.
  func discard(_ id: Item.ID) async {
    guard let item = items.first(where: { $0.id == id }), item.status != .uploading else { return }
    let store = store
    do {
      try await Self.offMain {
        guard let record = store.record(for: item.remote) else { return }
        try store.discard(record)
      }
      finish(id)
    } catch {
      setStatus(.failed(ErrorText.message(for: error)), id)
    }
  }

  private func finish(_ id: Item.ID) {
    sightings[id] = nil
    items.removeAll { $0.id == id }
  }

  private func setStatus(_ status: Status, _ id: Item.ID) {
    guard let index = items.firstIndex(where: { $0.id == id }) else { return }
    items[index].status = status
  }

  private static func offMain<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await Task.detached(priority: .userInitiated) { work() }.value
  }

  private static func offMain<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws
    -> T
  {
    try await Task.detached(priority: .userInitiated) { try work() }.value
  }
}
