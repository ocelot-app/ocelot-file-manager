import Foundation

/// Builds the updater for this copy of the app, or none: without a signing
/// key in the build a feed can never verify, so "Check for Updates…" keeps
/// opening the releases page.
@MainActor
enum UpdateSetup {
  static func makeModel(channel: String, operations: OperationCenter) -> UpdateModel? {
    guard let (configuration, keys, dataFolder) = settings(channel: channel) else { return nil }
    let verifier = UpdateSignatureVerifier(base64Keys: keys)
    guard verifier.hasKeys else { return nil }
    let transport = UpdateTransport(
      userAgent: userAgent(version: configuration.currentVersion),
      policy: configuration.urlPolicy)
    let pipeline = UpdatePipeline(
      configuration: configuration, transport: transport, verifier: verifier,
      codeSignature: SystemCodeSignature())
    #if DEBUG
      UpdateProbe.arm(pipeline: pipeline)
    #endif
    let model = UpdateModel(
      pipeline: pipeline,
      store: UpdatePreferencesStore(dataFolder: dataFolder))
    model.isBusy = { operations.isRunning }
    model.relaunch = { app, leftovers in UpdateRelauncher.relaunch(app: app, leftovers: leftovers) }
    return model
  }

  /// The app's version and the system's; the feed request adds who signed
  /// the copy (`UpdatePipeline.check`).
  static func userAgent(version: AppVersion) -> String {
    let system = AppVersion(ProcessInfo.processInfo.operatingSystemVersion)
    return "\(AppIdentity.systemName)/\(version) (macOS \(system))"
  }

  private typealias Settings = (UpdateConfiguration, keys: [String], dataFolder: URL)

  private static func settings(channel: String) -> Settings? {
    let stated = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
    guard let version = stated.flatMap(AppVersion.init),
      let feed = UpdateConfiguration.feedURL(channel: channel)
    else {
      NSLog("Update: the app's version or the feed address cannot be read; updates are off")
      return nil
    }
    let configuration = UpdateConfiguration(
      feedURL: feed, urlPolicy: .official, bundleID: AppIdentity.releaseBundleID, channel: channel,
      currentVersion: version,
      systemVersion: AppVersion(ProcessInfo.processInfo.operatingSystemVersion),
      installedApp: Bundle.main.bundleURL)
    #if DEBUG
      if let trial = trialSettings(from: configuration) { return trial }
    #endif
    return (configuration, UpdateKeys.production, PersistenceService.dataFolderURL)
  }

  #if DEBUG
    /// Trying the updater without a server or a developer certificate
    /// (scripts/update-selftest.sh): a feed file and its key come from the
    /// environment, the archive must sit in the feed's folder, and an
    /// unsigned build may replace an unsigned build. The switch and the last
    /// check are kept beside the feed, so a trial never moves the next check
    /// of the copy in daily use. Development builds only.
    private static func trialSettings(from configuration: UpdateConfiguration) -> Settings? {
      let environment = ProcessInfo.processInfo.environment
      guard let feedPath = environment["OCELOT_UPDATE_FEED"],
        let key = environment["OCELOT_UPDATE_KEY"]
      else { return nil }
      var trial = configuration
      trial.feedURL = URL(fileURLWithPath: feedPath)
      let folder = trial.feedURL.deletingLastPathComponent()
      trial.urlPolicy = .folder(folder)
      trial.acceptsUnsignedBuilds = true
      trial.bundleID = AppIdentity.bundleID  // the trial's update is another development build
      return (trial, [key], folder)
    }
  #endif
}
