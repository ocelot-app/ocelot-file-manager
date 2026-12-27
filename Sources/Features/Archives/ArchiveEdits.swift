import Foundation

/// Files opened from an archive in another app. Opening hands out a copy
/// kept in the app's data folder; when the app saves it, the user is asked
/// once whether the archive gets the change. After "Update" later saves of
/// that file go in without a question until Ocelot quits; after "Don't
/// Update" nothing is asked until the file is opened from the archive
/// again. A changed copy without an answer is asked about at the next
/// launch. Where the archive cannot be written, the changed file can be
/// saved beside it instead.
@MainActor
final class ArchiveEdits {
  typealias Record = ArchiveEditStore.Record
  typealias Stamp = ArchiveEditStore.Stamp

  struct UpdateQuestion: Equatable {
    let name: String
    let archiveName: String
  }

  struct SaveQuestion: Equatable {
    let name: String
    let archiveName: String
    /// Why the archive cannot take the file.
    let reason: String
  }

  /// How the user is asked. Only `.refused` gives the changes up; without
  /// an answer the copy stays, and the next save or launch asks again.
  struct Prompts {
    var update: @MainActor (UpdateQuestion) async -> ChoiceAlert.Answer
    var save: @MainActor (SaveQuestion) async -> ChoiceAlert.Answer
    /// Another folder for the changed file; the text says why one is needed.
    var chooseFolder: @MainActor (String) async -> URL?
  }

  /// The blocking update, given the handler for its progress (0…1).
  typealias Work = @Sendable (@escaping @Sendable (Double) -> Void) throws -> ArchiveEntryMark

  let store: ArchiveEditStore
  let prompts: Prompts
  var updater = ArchiveUpdater()
  var timing = RemoteEdits.Timing.standard
  /// How long the archive's volume may take to answer before the archive
  /// counts as not available.
  var probeTimeout = NetworkIO.statTimeout
  /// One cheap look at the archive; throws when it is not there. Replaced in tests.
  var probe: @Sendable (URL) throws -> Void = { archive in
    guard FSIdentity.exists(archive) else { throw ArchiveUpdateError.archiveMissing }
  }
  /// Tells the user something that needs no answer.
  var notify: ((String) -> Void)?
  /// An archive was written again: whatever shows it reads it again.
  var archiveChanged: ((URL) -> Void)?
  /// Runs an update where the user sees its progress and can cancel it;
  /// nil when it was cancelled. Without one the update runs unseen.
  var runVisibly:
    ((_ title: String, _ work: @escaping Work) async -> Result<ArchiveEntryMark, Error>?)?
  /// Whatever watches the store's folder lives as long as this does.
  var watch: AnyObject?

  /// A changed copy as it was last seen, and since when: it is asked about
  /// once it has stayed that way for `timing.settle`.
  private struct Sighting {
    let stamp: Stamp
    let since: ContinuousClock.Instant
  }

  private var sightings: [String: Sighting] = [:]
  /// Copies the user said "Update" about since launch.
  var updatesWithoutAsking: Set<String> = []
  /// Copies with a question or an update under way: looked at again when it ends.
  private var busy: Set<String> = []
  /// Saves left as they are for now (an update cancelled, no folder
  /// chosen): the copy stays, and the next save or the next launch asks.
  var leftForLater: [String: Stamp] = [:]
  /// Questions and updates run one at a time, in the order the saves were
  /// seen: the last in line, and by copy every one that has not ended.
  private var line: Task<Void, Never>?
  private var inLine: [String: Task<Void, Never>] = [:]
  /// An archive is being written: quitting waits for its end.
  var isUpdating = false
  private var recheck: Task<Void, Never>?
  /// After `retire` nothing new is asked or started.
  private(set) var isRetired = false
  /// The launch cleanup. An open waits for it: it would take the snapshot
  /// of an update that began meanwhile for a leftover.
  private var cleanup: Task<Void, Never>?

  init(store: ArchiveEditStore = ArchiveEditStore(), prompts: Prompts) {
    self.store = store
    self.prompts = prompts
  }

  /// Launch: old copies with nothing to lose go, and copies changed while
  /// the app was not running (or never answered about) are asked about.
  func start() async {
    await cleanedUp()
    await leaveThoseOnAbsentDisks()
    await check(settled: true)
  }

  /// A disk that is not connected at launch will probably be back, so its
  /// files are not asked about: the only answers would be another place or
  /// no changes at all. The next save, or the next launch, asks.
  private func leaveThoseOnAbsentDisks() async {
    let store = store
    let absent = await Self.offMain {
      store.records().filter { Self.isOnAbsentDisk($0.archive) }.map { ($0, store.state(of: $0)) }
    }
    for (record, state) in absent {
      if case .changed(let stamp?) = state { leftForLater[record.key] = stamp }
    }
  }

  /// `/Volumes/<disk>/…` with no such disk. Looks at `/Volumes` only, which
  /// always answers.
  nonisolated static func isOnAbsentDisk(_ archive: String) -> Bool {
    let parts = archive.split(separator: "/", maxSplits: 2)
    guard parts.count == 3, parts[0] == "Volumes" else { return false }
    let disks = try? FileManager.default.contentsOfDirectory(atPath: "/Volumes")
    return !(disks ?? []).contains(String(parts[1]))
  }

  private func cleanedUp() async {
    if cleanup == nil {
      cleanup = Task.detached(priority: .userInitiated) { [store] in store.sweep() }
    }
    await cleanup?.value
  }

  /// Stops what runs: a cancelled update leaves the old archive as it was.
  func retire() {
    isRetired = true
    recheck?.cancel()
    recheck = nil
    for waiting in inLine.values { waiting.cancel() }
  }

  /// How often `updateEnded` looks: quitting should not wait longer than it must.
  private static let endPoll: Duration = .milliseconds(20)

  /// For quitting, after `retire`: the archive that is being written is left
  /// alone and what was built beside it is removed. An open question is not
  /// waited for.
  func updateEnded() async {
    while isUpdating {
      do { try await Task.sleep(for: Self.endPoll) } catch { return }
    }
  }

  /// Every question asked and every update started so far has ended.
  func idle() async {
    while let waited = line {
      await waited.value
      if line == waited { line = nil }
    }
  }

  // MARK: Opening

  /// The file to hand to another app for `entry`, given the file extraction
  /// made of it. A copy with changes nobody answered about is handed out
  /// as it is, and the question is asked now.
  func localCopy(of entry: ArchiveEntry, in archive: URL, extracted: URL) async throws -> URL {
    await cleanedUp()
    let store = store
    let adoption = try await Self.offMain {
      try store.adopt(extracted, archive: archive, entry: entry)
    }
    leftForLater[adoption.record.key] = nil
    if adoption.holdsChanges { Task { await self.check(settled: true) } }
    return adoption.file
  }

  // MARK: Watching

  /// Looks at every copy again. Called when something was written under
  /// the store's folder, when the app comes forward, and after an update.
  /// `settled`: what is changed now counts as saved, without the wait.
  func check(settled: Bool = false) async {
    guard !isRetired else { return }
    let store = store
    let found = await Self.offMain { store.records().map { ($0, store.state(of: $0)) } }
    let now = ContinuousClock.now
    var waiting = false
    for (record, state) in found {
      let key = record.key
      // A folder or a link at the copy's place is nothing to put into an archive.
      guard case .changed(let stamp?) = state, !record.declined else {
        sightings[key] = nil
        continue
      }
      if leftForLater[key] == stamp || busy.contains(key) { continue }
      if let seen = sightings[key], seen.stamp == stamp {
        if settled || now - seen.since >= timing.settle {
          enqueue(key)
        } else {
          waiting = true
        }
      } else if settled {
        enqueue(key)
      } else {
        sightings[key] = Sighting(stamp: stamp, since: now)
        waiting = true
      }
    }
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

  private func enqueue(_ key: String) {
    busy.insert(key)
    sightings[key] = nil
    let previous = line
    let task = Task { [weak self] in
      await previous?.value
      if !Task.isCancelled { await self?.resolve(key) }
      self?.busy.remove(key)
      self?.inLine[key] = nil
      // A save that landed meanwhile is seen now.
      await self?.check()
    }
    inLine[key] = task
    line = task
  }

  // MARK: The update's task

  /// Nil when the update was cancelled.
  func run(title: String, _ work: @escaping Work) async
    -> Result<ArchiveEntryMark, Error>?
  {
    if let runVisibly { return await runVisibly(title, work) }
    let job = Task.detached(priority: .userInitiated) { try work { _ in } }
    do {
      return .success(
        try await withTaskCancellationHandler {
          try await job.value
        } onCancel: {
          job.cancel()
        })
    } catch is CancellationError {
      return nil
    } catch {
      return .failure(error)
    }
  }

  static func offMain<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await Task.detached(priority: .userInitiated) { work() }.value
  }

  static func offMain<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await Task.detached(priority: .userInitiated) { try work() }.value
  }
}
