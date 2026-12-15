import Foundation

/// Seatbelt confinement for every process a plugin runs — a tier-B child and
/// each tool a tier-A script spawns (PLUGINS.md §4.1). TCC grants follow the
/// responsible process, so an unconfined child could read whatever Ocelot may
/// read, use the network, write anywhere and reach system services in
/// Ocelot's name.
///
/// The profile text is a constant: folders reach it only as `-D` parameters,
/// never by string interpolation, so a quote or parenthesis in a folder name
/// cannot change the policy. Every rule below was checked against a live
/// process (PluginSeatbeltTests runs the same probes).
struct PluginSeatbelt {
  /// Deprecated since macOS 10.8 but still shipped and used by Apple's own
  /// tooling. When it is missing, nothing runs unconfined: launches refuse.
  static let launcherPath = "/usr/bin/sandbox-exec"

  /// Real paths: Seatbelt matches resolved paths (`/private/var/…`, not `/var/…`).
  let dataFolder: String
  let temporaryFolder: String
  let homeFolder: String
  /// The roots holding every plugin's folders: closed, then the plugin's own
  /// two are opened again — one plugin never reads another's data or files
  /// in flight (a token cached there would otherwise be readable by all).
  var dataRoot: String { (dataFolder as NSString).deletingLastPathComponent }
  var temporaryRoot: String { (temporaryFolder as NSString).deletingLastPathComponent }
  let allowsNetwork: Bool
  /// Rules the self-test appends for an experiment; never set for a real plugin.
  var experimentalRules: [String] = []
  /// The self-test's way to try a profile variant; never set for a real plugin.
  var profileTransform: ((String) -> String)?

  /// Home-relative places holding credentials, mail, messages and browser
  /// profiles. Reads stay open elsewhere (see `profile`), so these are named.
  static let privateHomeAreas = [
    ".ssh",
    ".gnupg",
    ".aws",
    ".config/gcloud",
    ".docker",
    ".kube",
    ".netrc",
    "Library/Keychains",
    "Library/Cookies",
    "Library/Mail",
    "Library/Messages",
    "Library/Safari",
    "Library/Containers/com.apple.mail",
    "Library/Containers/com.apple.Safari",
    "Library/Application Support/Google/Chrome",
    "Library/Application Support/Firefox",
  ]

  /// Mach services a plugin must never reach: the clipboard (a copied
  /// password), the keychain daemon (a credential prompt in Ocelot's name),
  /// Apple Events, launchd (code that outlives the sandbox) and the privacy
  /// daemon — a plugin may use the folder access Ocelot already has, but can
  /// never ask the user for more in Ocelot's name (checked in the app: a
  /// granted folder stays readable with tccd denied; an ungranted one is
  /// refused instead of prompting).
  static let deniedMachServices = [
    "com.apple.pasteboard.1",
    "com.apple.SecurityServer",
    "com.apple.securityd.xpc",
    "com.apple.coreservices.appleevents",
    "com.apple.tccd",
    "com.apple.tccd.system",
  ]
  static let deniedMachServicePrefixes = [
    "com.apple.xpc.launchd"
  ]

  /// Resolves every folder; the data and temporary folders must exist.
  init(dataFolder: URL, temporaryFolder: URL, homeFolder: URL, allowsNetwork: Bool) throws {
    self.dataFolder = try Self.realPath(dataFolder)
    self.temporaryFolder = try Self.realPath(temporaryFolder)
    self.homeFolder = try Self.realPath(homeFolder)
    self.allowsNetwork = allowsNetwork
  }

  /// `sandbox-exec` arguments that run `entry` (followed by `arguments`) under the profile.
  func arguments(entry: String, arguments: [String] = []) -> [String] {
    [
      "-p", profile,
      "-D", "DATA_DIR=\(dataFolder)",
      "-D", "TEMP_DIR=\(temporaryFolder)",
      "-D", "DATA_ROOT=\(dataRoot)",
      "-D", "TEMP_ROOT=\(temporaryRoot)",
      "-D", "HOME_DIR=\(homeFolder)",
      "--", entry,
    ] + arguments
  }

  /// Reads stay allowed outside the private areas: a child is long-lived (tier
  /// B) or cannot know which paths the user will select later, so the profile
  /// cannot list them up front. Writes are the plugin's two folders only — not
  /// the user's temporary folder around them, where Ocelot and other apps keep
  /// files in flight (extracted archives, `TemporaryItems`). Tools that save
  /// through that folder whatever `$TMPDIR` says (ImageIO's `sips`) fail: a
  /// narrow allowance (the folder node plus UUID-named files, which is all
  /// `sips` visibly touches) was tried and is not enough for it. In SBPL the
  /// last matching rule wins, so order is the policy: broad first, exceptions after.
  var profile: String {
    let text = baseProfile
    return profileTransform?(text) ?? text
  }

  private var baseProfile: String {
    let privateAreas = Self.privateHomeAreas
      .map { #"(subpath (string-append (param "HOME_DIR") "/\#($0)"))"# }
      .joined(separator: "\n  ")
    let services =
      Self.deniedMachServices.map { #"(global-name "\#($0)")"# }
      + Self.deniedMachServicePrefixes.map { #"(global-name-prefix "\#($0)")"# }
    return """
      (version 1)
      (allow default)
      (deny network*)
      \(allowsNetwork ? "(allow network-outbound (remote ip))" : "")
      (deny appleevent-send)
      (deny lsopen)
      (deny user-preference-write)
      (deny mach-register)
      (deny mach-lookup
        \(services.joined(separator: "\n  ")))
      \(experimentalRules.joined(separator: "\n"))
      (deny signal)
      (allow signal (target self))
      (allow signal (target children))
      (deny sysctl-write)
      (deny nvram*)
      (deny file-write*)
      (allow file-write*
        (literal "/dev/null")
        (literal "/dev/zero")
        (literal "/dev/dtracehelper"))
      (deny file-read* file-write*
        (subpath (param "DATA_ROOT"))
        (subpath (param "TEMP_ROOT")))
      (allow file-read* file-write*
        (subpath (param "DATA_DIR"))
        (subpath (param "TEMP_DIR")))
      (deny file-read* file-write*
        \(privateAreas))
      """
  }

  // MARK: Folders

  /// Writable roots for the plugins installed in `<root>/Plugins/<id>`: the
  /// durable `<root>/PluginData/<id>` and a temporary folder per plugin.
  static func dataRoot(besidePluginFolder folder: URL) -> URL {
    folder.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(
      "PluginData", isDirectory: true)
  }

  static var defaultTemporaryRoot: URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(
      "OcelotFM-Plugins", isDirectory: true)
  }

  /// A folder name for `id` that is one safe path component and distinct for
  /// distinct ids: percent-encoding is injective, and a leading dot is encoded
  /// so "." and ".." cannot name a parent folder.
  static func folderName(for id: String) -> String {
    let encoded = id.addingPercentEncoding(withAllowedCharacters: folderNameCharacters) ?? ""
    guard encoded.hasPrefix(".") else { return encoded }
    return "%2E" + encoded.dropFirst()
  }

  private static let folderNameCharacters =
    CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._")

  /// Creates `root/<folderName(id)>` and checks it still resolves inside
  /// `root`: a symlink planted there must not widen the writable area, and an
  /// empty id (which would name `root` itself) is refused the same way.
  static func makeFolder(for id: String, in root: URL) throws -> URL {
    let folder = root.appendingPathComponent(folderName(for: id), isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let resolvedRoot = try realPath(root)
    guard try realPath(folder).hasPrefix(resolvedRoot + "/") else {
      throw PluginError.scriptError("\(folder.path) resolves outside \(root.path)")
    }
    return folder
  }

  static func realPath(_ url: URL) throws -> String {
    guard let resolved = realpath(url.path, nil) else {
      throw PluginError.scriptError(
        "cannot resolve \(url.path): \(String(cString: strerror(errno)))")
    }
    defer { free(resolved) }
    return String(cString: resolved)
  }
}
