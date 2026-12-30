import Foundation
import Observation

/// The updater as the app sees it: the daily check, the window's state and
/// the one click that downloads, verifies and installs a new version.
@MainActor
@Observable
final class UpdateModel {
  enum Phase: Equatable {
    case idle
    case checking
    case upToDate
    case available(UpdateFeed)
    case downloading(UpdateFeed, received: Int64)
    case verifying(UpdateFeed)
    /// Downloaded and verified, held back by running file operations.
    case ready(StagedUpdate)
    case installing(UpdateFeed)
    case failed(String)
    /// The site was not reached or gave no answer: there may be no new version.
    case checkFailed(String)

    /// A check started by the schedule must not take the window away from
    /// an update the user is in the middle of.
    var allowsScheduledCheck: Bool {
      switch self {
      case .idle, .upToDate, .available, .failed, .checkFailed: return true
      case .checking, .downloading, .verifying, .ready, .installing: return false
      }
    }
  }

  /// The schedule's delays; tests run it on short ones.
  struct Timing {
    /// Launch has its own work; the first check waits until it is over.
    var launchDelay: Duration = .seconds(20)
    /// How old the last check may get.
    var checkInterval: TimeInterval = 24 * 60 * 60
    /// How often the schedule looks at the clock: the app runs for weeks,
    /// and the switch may be turned on at any time.
    var pollInterval: Duration = .seconds(60 * 60)
  }

  private(set) var phase = Phase.idle
  /// Why this copy cannot install the offered version; the window then
  /// sends the user to the download page instead.
  private(set) var blocker: String?
  /// Installing will ask for an administrator's password: the app belongs
  /// to another account, or its folder may not be changed by this one.
  private(set) var needsAdministrator = false
  /// Why the switch could not be saved; nil once it is.
  private(set) var saveError: String?
  var checksAutomatically: Bool { preferences.checksAutomatically }
  var currentVersion: String { pipeline.configuration.currentVersion.description }

  @ObservationIgnored var timing = Timing()
  @ObservationIgnored var now: () -> Date = Date.init
  /// File operations are running: the app must not quit under them.
  @ObservationIgnored var isBusy: () -> Bool = { false }
  @ObservationIgnored var presentWindow: () -> Void = {}
  /// Starts the installed app again once this one has quit; the second
  /// argument is the update's folder, to be removed then.
  @ObservationIgnored var relaunch: (URL, URL) -> Void = { _, _ in }

  @ObservationIgnored private let pipeline: UpdatePipeline
  @ObservationIgnored private let store: UpdatePreferencesStore
  private var preferences = UpdatePreferences()
  @ObservationIgnored private var hasLoaded = false
  /// Once the user changed the switch, that is what it shows, whatever a load reads.
  @ObservationIgnored private var switchChanged = false
  /// Grows with every check, install and cancel: a result that arrives for
  /// an older number is dropped.
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private(set) var work: Task<Void, Never>?
  @ObservationIgnored private var schedule: Task<Void, Never>?
  @ObservationIgnored private(set) var pendingSave: Task<Void, Never>?
  /// Whether the schedule may run for this copy, found out once.
  @ObservationIgnored private var scheduleAllowed: Bool?

  init(pipeline: UpdatePipeline, store: UpdatePreferencesStore) {
    self.pipeline = pipeline
    self.store = store
  }

  /// Ends the schedule and whatever is in flight; the owner is going away.
  func retire() {
    schedule?.cancel()
    work?.cancel()
  }

  // MARK: Preferences

  func load() async {
    guard !hasLoaded else { return }
    let saved = await store.load()
    guard !hasLoaded else { return }
    hasLoaded = true
    if !switchChanged { preferences.checksAutomatically = saved.checksAutomatically }
    preferences.lastCheck = saved.lastCheck
    preferences.lastRunVersion = saved.lastRunVersion
  }

  func setChecksAutomatically(_ enabled: Bool) {
    switchChanged = true
    preferences.checksAutomatically = enabled
    persist()
  }

  /// Saves follow one another, each writing the preferences as they are
  /// when its turn comes, so the file ends with the newest.
  private func persist() {
    pendingSave = Task { [previous = pendingSave] in
      await previous?.value
      await load()
      do {
        try await store.save(preferences)
        saveError = nil
      } catch {
        saveError = String(localized: "Could not save the setting: \(error.localizedDescription)")
      }
    }
  }

  // MARK: After an update

  /// Records the version that runs now. The sentence for the user when an
  /// older one ran before, however the new one got here; nil otherwise, and
  /// when the record cannot be kept: the next launch would say it again.
  func noteLaunch() async -> String? {
    await load()
    let current = pipeline.configuration.currentVersion
    guard preferences.lastRunVersion != current.description else { return nil }
    let isUpdate = preferences.isUpdate(to: current)
    preferences.lastRunVersion = current.description
    persist()
    await pendingSave?.value
    guard isUpdate, saveError == nil else { return nil }
    return String(localized: "Ocelot was updated to version \(current.description).")
  }

  // MARK: Checking

  /// Ocelot ▸ Check for Updates…: the window opens at once and shows the answer.
  func checkNow() {
    presentWindow()
    guard phase.allowsScheduledCheck else { return }
    check(showingProgress: true)
  }

  /// The daily check, for a copy the developer signed and while the switch is on.
  func startSchedule() {
    guard schedule == nil else { return }
    let timing = timing
    schedule = Task { [weak self] in
      try? await Task.sleep(for: timing.launchDelay)
      while !Task.isCancelled {
        await self?.checkIfDue()
        try? await Task.sleep(for: timing.pollInterval)
      }
    }
  }

  private func checkIfDue() async {
    await load()
    guard preferences.checksAutomatically, phase.allowsScheduledCheck,
      preferences.isCheckDue(now: now(), interval: timing.checkInterval),
      await mayRunSchedule()
    else { return }
    check(showingProgress: false)
    await work?.value
  }

  /// A copy built from the source code never asks by itself: it could not
  /// install the answer, and the site is not its developer's.
  private func mayRunSchedule() async -> Bool {
    if let scheduleAllowed { return scheduleAllowed }
    let pipeline = pipeline
    let allowed = await Task.detached(priority: .utility) {
      pipeline.isDeveloperBuild || pipeline.configuration.acceptsUnsignedBuilds
    }.value
    scheduleAllowed = allowed
    return allowed
  }

  /// A scheduled check is silent unless it finds a version: its failures are
  /// logged, and the window stays as it is.
  private func check(showingProgress: Bool) {
    generation += 1
    let run = generation
    work?.cancel()
    if showingProgress {
      phase = .checking
      blocker = nil
    }
    work = Task { [pipeline] in
      do {
        let feed = try await pipeline.check()
        guard run == generation else { return }
        preferences.lastCheck = now()
        persist()
        guard let feed else {
          if showingProgress { phase = .upToDate }
          return
        }
        let place = await Task.detached(priority: .utility) {
          (blocker: pipeline.blocker(for: feed), needsAdministrator: pipeline.needsAdministrator)
        }.value
        guard run == generation else { return }
        blocker = place.blocker?.localizedDescription
        needsAdministrator = place.needsAdministrator
        phase = .available(feed)
        if !showingProgress { presentWindow() }
      } catch {
        guard run == generation, !(error is CancellationError) else { return }
        // The site will not answer this copy tomorrow either.
        if error as? UpdateError == .notOfficialBuild { scheduleAllowed = false }
        if showingProgress {
          phase = .checkFailed(error.localizedDescription)
        } else {
          NSLog("Update: the scheduled check failed: %@", String(describing: error))
        }
      }
    }
  }

  // MARK: Installing

  /// Install and Relaunch: downloads and verifies the offered version, then
  /// installs it, unless file operations are running by then.
  func install() {
    switch phase {
    case .available(let feed) where blocker == nil:
      prepare(feed)
    case .ready(let staged):
      finish(staged)
    default:
      return
    }
  }

  private func prepare(_ feed: UpdateFeed) {
    generation += 1
    let run = generation
    phase = .downloading(feed, received: 0)
    work = Task { [pipeline] in
      do {
        let staged = try await pipeline.prepare(feed) { received in
          Task { @MainActor in self.noteProgress(received, of: feed, run: run) }
        }
        guard run == generation else {
          await Self.discard(staged, with: pipeline)
          return
        }
        phase = .ready(staged)
        finish(staged)
      } catch {
        guard run == generation else { return }
        phase = error is CancellationError ? .available(feed) : .failed(error.localizedDescription)
      }
    }
  }

  /// Progress reports are separate hops to the main actor and may land late:
  /// only the download they belong to, while it still downloads, takes them.
  private func noteProgress(_ received: Int64, of feed: UpdateFeed, run: Int) {
    guard run == generation, case .downloading = phase else { return }
    phase =
      received >= feed.archive.size ? .verifying(feed) : .downloading(feed, received: received)
  }

  private func finish(_ staged: StagedUpdate) {
    guard !isBusy() else { return }
    generation += 1
    let run = generation
    phase = .installing(staged.feed)
    work = Task { [pipeline] in
      do {
        try await Task.detached { try pipeline.install(staged) }.value
        relaunch(pipeline.configuration.installedApp, staged.folder)
      } catch {
        await Self.discard(staged, with: pipeline)
        guard run == generation else { return }
        // No password given: the offer stays, as before the click.
        let cancelled = error as? UpdateError == .installCancelled
        phase = cancelled ? .available(staged.feed) : .failed(error.localizedDescription)
      }
    }
  }

  /// Cancel while downloading or verifying: back to the offer.
  func cancelDownload() {
    switch phase {
    case .downloading(let feed, _), .verifying(let feed):
      generation += 1
      work?.cancel()
      phase = .available(feed)
    default:
      return
    }
  }

  /// Later, or the window closed: nothing goes on behind the user's back,
  /// and a download in flight or waiting is thrown away. An install that is
  /// moving the app into place is past stopping.
  func dismiss() {
    if case .installing = phase { return }
    generation += 1
    work?.cancel()
    if case .ready(let staged) = phase {
      Task { [pipeline] in await Self.discard(staged, with: pipeline) }
    }
    phase = .idle
    blocker = nil
    needsAdministrator = false
  }

  nonisolated private static func discard(
    _ staged: StagedUpdate, with pipeline: UpdatePipeline
  ) async {
    await Task.detached(priority: .utility) { pipeline.discard(staged) }.value
  }
}
