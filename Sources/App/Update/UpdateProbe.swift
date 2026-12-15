#if DEBUG
  import Foundation

  /// `-OcelotTryUpdate YES` / `relaunch` (scripts/update-selftest.sh), with
  /// the trial feed from the environment. `YES` checks, downloads, verifies
  /// and installs without a window or a relaunch, says what happened and
  /// quits; `relaunch` goes the user's way instead: Check for Updates…,
  /// then Install and Relaunch, through the window and the real relaunch.
  enum UpdateProbe {
    private static var mode: String? { DebugProbes.string("OcelotTryUpdate") }
    /// How long the window path may take before the probe gives up: a
    /// local feed answers at once, so anything near this is a hang.
    private static let windowRunLimit: Duration = .seconds(60)
    private static let pollInterval: Duration = .milliseconds(200)
    @MainActor private static var windowRunArmed = false

    @MainActor
    static func arm(pipeline: UpdatePipeline) {
      guard let mode, mode != "relaunch" else { return }
      Task.detached {
        do {
          guard let feed = try await pipeline.check() else {
            finish("OcelotTryUpdate: the feed offers nothing newer", status: 1)
          }
          let staged = try await pipeline.prepare(feed, progress: { _ in })
          try pipeline.install(staged)
          pipeline.discard(staged)
          finish("OcelotTryUpdate: installed \(feed.version)", status: 0)
        } catch {
          finish("OcelotTryUpdate: \(error)", status: 1)
        }
      }
      // The work above needs no main thread; nothing else of the app starts.
      dispatchMain()
    }

    /// Called once the window can be opened; the scene calls it on every
    /// body evaluation, so it arms once.
    @MainActor
    static func armWindowRun(model: UpdateModel) {
      guard mode == "relaunch", !windowRunArmed else { return }
      windowRunArmed = true
      let relaunch = model.relaunch
      model.relaunch = { app, leftovers in
        report("OcelotTryUpdate: relaunching \(app.path), leftovers \(leftovers.path)")
        relaunch(app, leftovers)
      }
      Task { @MainActor in await runWindowPath(model) }
    }

    @MainActor
    private static func runWindowPath(_ model: UpdateModel) async {
      model.checkNow()
      let deadline = ContinuousClock.now + windowRunLimit
      var installing = false
      while ContinuousClock.now < deadline {
        switch model.phase {
        case .available(let feed) where !installing:
          report("OcelotTryUpdate: offered \(feed.version)")
          installing = true
          model.install()
        case .upToDate:
          finish("OcelotTryUpdate: the feed offers nothing newer", status: 1)
        case .failed(let reason):
          finish("OcelotTryUpdate: \(reason)", status: 1)
        default:
          break
        }
        try? await Task.sleep(for: pollInterval)
      }
      finish("OcelotTryUpdate: no relaunch within \(windowRunLimit)", status: 1)
    }

    private static func report(_ message: String) {
      FileHandle.standardError.write(Data((message + "\n").utf8))
    }

    private static func finish(_ message: String, status: Int32) -> Never {
      report(message)
      exit(status)
    }
  }
#endif
