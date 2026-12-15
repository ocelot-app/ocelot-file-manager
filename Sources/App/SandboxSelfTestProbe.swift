#if DEBUG
  import Foundation

  /// `-OcelotSandboxSelfTest <report path>`: runs every Seatbelt probe
  /// (interactive ones included: a development machine, with the app's own
  /// privacy grants) a moment after launch and writes the report there.
  enum SandboxSelfTestProbe {
    /// Long enough for the app to finish launching before processes are spawned.
    private static let startDelay: Duration = .seconds(2)

    static func arm() {
      guard let report = DebugProbes.string("OcelotSandboxSelfTest") else { return }
      Task.detached(priority: .userInitiated) {
        try? await Task.sleep(for: startDelay)
        var configuration = SandboxSelfTest.Configuration(
          dataRoot: PluginSeatbelt.dataRoot(
            besidePluginFolder: PluginCatalog.defaultDirectory.appendingPathComponent("x")),
          temporaryRoot: PluginSeatbelt.defaultTemporaryRoot)
        configuration.hostBundleID = Bundle.main.bundleIdentifier
        configuration.includeInteractive = true
        let text = SandboxSelfTest.report(SandboxSelfTest.run(configuration))
        do {
          try (text + "\n").write(toFile: report, atomically: true, encoding: .utf8)
        } catch {
          DebugProbes.log(
            "OcelotSandboxSelfTest: cannot write \(report): \(error.localizedDescription)")
        }
        DebugProbes.log("OcelotSandboxSelfTest done")
      }
    }
  }
#endif
