import Foundation

/// Reads and checks code signatures. The system's own check lives in
/// Services; this is the seam the pipeline and its tests go through.
public protocol CodeSignatureChecking: Sendable {
  /// The Team ID of the developer who signed the app; nil for an unsigned
  /// app or one signed without a developer certificate.
  func teamID(ofAppAt app: URL) -> String?
  /// Throws unless the app's signature is valid and names `bundleID`. With a
  /// team: signed by that developer and notarized. Without: any valid signature.
  func check(appAt app: URL, bundleID: String, teamID: String?) throws
  /// What `check` asks of the signature, as text for a check in another
  /// process; nil when the ids cannot be ones.
  func requirement(bundleID: String, teamID: String?) -> String?
}

/// What one build of the app needs to know to update itself.
public struct UpdateConfiguration: Sendable {
  public var feedURL: URL
  public var urlPolicy: UpdateURLPolicy
  public var bundleID: String
  /// The edition's feed: a build never takes another edition's release.
  public var channel: String
  public var currentVersion: AppVersion
  public var systemVersion: AppVersion
  /// The running app's bundle, which a new version replaces.
  public var installedApp: URL
  /// A copy without a developer's signature may update to another such copy.
  /// Only development builds trying the updater set this; a released build
  /// insists on its own developer and on notarization.
  public var acceptsUnsignedBuilds = false
  /// A new, empty folder for the given app's update, on its volume where
  /// possible, so the new version can be moved into place without a copy.
  public var makeStagingFolder: @Sendable (URL) throws -> URL = { app in
    try UpdatePackage.makeStagingFolder(forAppAt: app)
  }
  /// Swaps the installed app for the new one with an administrator's
  /// password (`AdministratorExchange`); tests put a stand-in here.
  public var exchangeAsAdministrator: @Sendable (AdministratorExchange.Request) throws -> Void = {
    try AdministratorExchange.exchange($0)
  }

  public init(
    feedURL: URL, urlPolicy: UpdateURLPolicy, bundleID: String, channel: String,
    currentVersion: AppVersion, systemVersion: AppVersion, installedApp: URL
  ) {
    self.feedURL = feedURL
    self.urlPolicy = urlPolicy
    self.bundleID = bundleID
    self.channel = channel
    self.currentVersion = currentVersion
    self.systemVersion = systemVersion
    self.installedApp = installedApp
  }

  /// The feed of an edition on the app's site.
  public static func feedURL(channel: String) -> URL? {
    URL(string: "\(AppIdentity.websiteAddress)/updates/\(channel).json")
  }
}

/// A new version downloaded, unpacked and verified, waiting to be moved into place.
public struct StagedUpdate: Equatable, Sendable {
  public let feed: UpdateFeed
  public let app: URL
  /// The folder everything of this update lives in; removing it discards the update.
  public let folder: URL
}

/// The steps of an update, each refusing to go on at the first doubt:
/// check → prepare (download, unpack, verify) → install.
public struct UpdatePipeline: Sendable {
  public let configuration: UpdateConfiguration
  private let transport: UpdateTransport
  private let verifier: any UpdateSignatureVerifying
  private let codeSignature: any CodeSignatureChecking

  public init(
    configuration: UpdateConfiguration, transport: UpdateTransport,
    verifier: any UpdateSignatureVerifying, codeSignature: any CodeSignatureChecking
  ) {
    self.configuration = configuration
    self.transport = transport
    self.verifier = verifier
    self.codeSignature = codeSignature
  }

  /// The release the feed announces, or nil when the running version is the
  /// newest: an older or equal version is never offered, whoever signed it.
  public func check() async throws -> UpdateFeed? {
    // The site answers a copy signed by someone else with `notOfficialBuild`.
    let team = developerTeam ?? UpdateTransport.unsignedTeam
    let file = try await transport.data(
      from: configuration.feedURL, limit: UpdateLimits.feedBytes,
      headers: [UpdateTransport.teamHeader: team])
    let expectation = UpdateFeed.Expectation(
      bundleID: configuration.bundleID, channel: configuration.channel,
      urlPolicy: configuration.urlPolicy)
    let feed = try UpdateFeed.read(file, expecting: expectation, verifier: verifier)
    return feed.version > configuration.currentVersion ? feed : nil
  }

  /// Why this copy cannot install `feed`, if anything: its place on disk, its
  /// own signature, or a macOS older than the release needs.
  public func blocker(for feed: UpdateFeed) -> UpdateError? {
    if feed.minimumSystem > configuration.systemVersion {
      return .needsNewerSystem(feed.minimumSystem.description)
    }
    if let blocker = UpdatePackage.installBlocker(forAppAt: configuration.installedApp) {
      return .cannotInstallHere(blocker)
    }
    if developerTeam == nil, !configuration.acceptsUnsignedBuilds {
      return .cannotInstallHere(.notDeveloperBuild)
    }
    return nil
  }

  /// Whether macOS must ask for an administrator's password to replace the app.
  public var needsAdministrator: Bool {
    UpdatePackage.needsAdministrator(toReplaceAppAt: configuration.installedApp)
  }

  /// Whether the running app is one the developer signed.
  public var isDeveloperBuild: Bool { developerTeam != nil }

  private var developerTeam: String? {
    codeSignature.teamID(ofAppAt: configuration.installedApp)
  }

  /// Downloads the archive, checks its size and SHA-256 against the signed
  /// feed, unpacks it and checks the app inside: its bundle id, its version
  /// and its code signature. Leaves nothing behind when any of it fails.
  public func prepare(
    _ feed: UpdateFeed, progress: @escaping @Sendable (Int64) -> Void
  ) async throws -> StagedUpdate {
    if let blocker = blocker(for: feed) { throw blocker }
    let folder: URL
    do {
      folder = try configuration.makeStagingFolder(configuration.installedApp)
    } catch {
      throw UpdateError.installFailed(error.localizedDescription)
    }
    do {
      let archive = folder.appendingPathComponent("update.zip")
      let digest = try await transport.download(
        from: feed.archive.url, to: archive, size: feed.archive.size, progress: progress)
      guard digest == feed.archive.sha256 else { throw UpdateError.archiveChecksumMismatch }
      try Task.checkCancellation()
      let app = try UpdatePackage.unpack(archive, into: folder.appendingPathComponent("unpacked"))
      try verify(app, announcedBy: feed)
      try Task.checkCancellation()
      return StagedUpdate(feed: feed, app: app, folder: folder)
    } catch {
      discard(folder)
      throw error
    }
  }

  /// Moves the prepared app into place. Its signature is checked once more
  /// first: the folder it waited in is the user's, and time has passed.
  /// Blocks while macOS asks for an administrator's password, when it must;
  /// root then checks the app again, since that takes as long as the user does.
  public func install(_ staged: StagedUpdate) throws {
    try verify(staged.app, announcedBy: staged.feed)
    let installed = configuration.installedApp
    if needsAdministrator {
      guard
        let requirement = codeSignature.requirement(
          bundleID: configuration.bundleID, teamID: developerTeam)
      else { throw UpdateError.codeSignatureInvalid }
      try configuration.exchangeAsAdministrator(
        .init(
          installed: installed, new: staged.app, version: staged.feed.version,
          requirement: requirement))
    } else {
      try UpdatePackage.exchange(installed: installed, with: staged.app)
    }
  }

  public func discard(_ staged: StagedUpdate) { discard(staged.folder) }

  private func discard(_ folder: URL) {
    do {
      try FileManager.default.removeItem(at: folder)
    } catch {
      NSLog("Update: the staging folder could not be removed: %@", String(describing: error))
    }
  }

  private func verify(_ app: URL, announcedBy feed: UpdateFeed) throws {
    let identity = try UpdatePackage.identity(ofAppAt: app)
    guard identity.bundleID == configuration.bundleID, identity.version == feed.version,
      identity.version > configuration.currentVersion
    else { throw UpdateError.archiveContentUnexpected }
    try codeSignature.check(
      appAt: app, bundleID: configuration.bundleID, teamID: developerTeam)
  }
}
