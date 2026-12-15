import Foundation

/// Where a runtime's tools and worker may write, what launches them, and how
/// long a tier-B handshake may take. Fixed when the runtime is made: the
/// runtime reads them on its plugin queue, so nothing may change them later.
public struct RuntimeEnvironment: Sendable {
  /// Nil: `PluginData` beside the Plugins folder.
  public var dataRoot: URL?
  public var temporaryRoot: URL
  /// Tests point this at a missing file to prove a launch fails closed.
  public var sandboxLauncherPath: String
  /// Tier B only; tests shorten the handshake.
  public var initializeTimeout: TimeInterval

  /// Nil arguments take the production values.
  public init(
    dataRoot: URL? = nil, temporaryRoot: URL? = nil, sandboxLauncherPath: String? = nil,
    initializeTimeout: TimeInterval = 5
  ) {
    self.dataRoot = dataRoot
    self.temporaryRoot = temporaryRoot ?? PluginSeatbelt.defaultTemporaryRoot
    self.sandboxLauncherPath = sandboxLauncherPath ?? PluginSeatbelt.launcherPath
    self.initializeTimeout = initializeTimeout
  }

  func dataRoot(besidePluginFolder folder: URL) -> URL {
    dataRoot ?? PluginSeatbelt.dataRoot(besidePluginFolder: folder)
  }
}
