import Foundation

/// Plugin children and spawned tools get a small, predictable environment
/// instead of everything Ocelot inherited from the login session. `PATH` is
/// the fixed tool search list, never the user's (a user-writable folder
/// first in `$PATH` would let a planted binary shadow the system's).
enum ChildEnvironment {
  static let passthroughKeys: Set<String> = ["HOME", "USER", "LANG", "LC_ALL", "SHELL"]

  static var minimal: [String: String] {
    var environment = ProcessInfo.processInfo.environment.filter {
      passthroughKeys.contains($0.key)
    }
    environment["PATH"] = SandboxedTool.searchDirectories.joined(separator: ":")
    return environment
  }

  /// `TMPDIR` is the plugin's own temporary folder (the only one it may write
  /// besides `OCELOT_PLUGIN_DATA`), so well-behaved tools stay inside the profile.
  static func forPlugin(_ seatbelt: PluginSeatbelt) -> [String: String] {
    var environment = minimal
    environment["TMPDIR"] = seatbelt.temporaryFolder + "/"
    environment["OCELOT_PLUGIN_DATA"] = seatbelt.dataFolder
    return environment
  }
}
