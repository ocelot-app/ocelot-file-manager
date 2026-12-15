import Foundation

/// Host-API permission. Deny by default; unknown wire strings parse to nil and
/// make the whole manifest incompatible (PLUGINS.md §4).
public enum Permission: Hashable, Codable, Sendable {
  case selectionRead
  case fileReadText
  case openURL
  /// Outbound IP connections from the processes the plugin runs: its tier-B
  /// child, or the tools a tier-A script spawns.
  case networkClient
  /// Run one tool by name, confined by the plugin's Seatbelt profile.
  case processSpawn(tool: String)
  /// Tier A: open a folder of the context in the app with this bundle id.
  case appOpen(bundleID: String)

  /// Manifest wire form: "selection.read", "file.readText", "openURL",
  /// "network.client", "process.spawn:<tool>", "app.open:<bundle id>".
  public init?(string: String) {
    switch string {
    case "selection.read": self = .selectionRead
    case "file.readText": self = .fileReadText
    case "openURL": self = .openURL
    case "network.client": self = .networkClient
    default:
      if string.hasPrefix(Self.spawnPrefix) {
        let tool = String(string.dropFirst(Self.spawnPrefix.count))
        guard Self.isValidToolName(tool) else { return nil }
        self = .processSpawn(tool: tool)
      } else if string.hasPrefix(Self.appOpenPrefix) {
        let bundleID = String(string.dropFirst(Self.appOpenPrefix.count))
        guard Self.isValidBundleID(bundleID) else { return nil }
        self = .appOpen(bundleID: bundleID)
      } else {
        return nil
      }
    }
  }

  private static let spawnPrefix = "process.spawn:"
  private static let appOpenPrefix = "app.open:"
  /// A tool is a file name inside one of the search folders: letters, digits,
  /// `.`, `_`, `+`, `-`; no separators, no dot-names, at most 64 characters.
  static let maxToolNameLength = 64
  static let maxBundleIDLength = 255

  public static func isValidToolName(_ tool: String) -> Bool {
    guard !tool.isEmpty, tool.count <= maxToolNameLength, tool != ".", tool != "..",
      !tool.hasPrefix("-")
    else { return false }
    return tool.unicodeScalars.allSatisfy { toolNameScalars.contains($0) }
  }

  /// Reverse-DNS: letters, digits, `.` and `-`, with a dot somewhere.
  public static func isValidBundleID(_ bundleID: String) -> Bool {
    guard !bundleID.isEmpty, bundleID.count <= maxBundleIDLength, bundleID.contains("."),
      !bundleID.hasPrefix("."), !bundleID.hasSuffix(".")
    else { return false }
    return bundleID.unicodeScalars.allSatisfy { bundleIDScalars.contains($0) }
  }

  private static let toolNameScalars = CharacterSet.alphanumerics.intersection(
    .init(charactersIn: Unicode.Scalar(0)...Unicode.Scalar(127))
  )
  .union(.init(charactersIn: "._+-"))
  private static let bundleIDScalars = CharacterSet.alphanumerics.intersection(
    .init(charactersIn: Unicode.Scalar(0)...Unicode.Scalar(127))
  )
  .union(.init(charactersIn: ".-"))

  public var wireString: String {
    switch self {
    case .selectionRead: return "selection.read"
    case .fileReadText: return "file.readText"
    case .openURL: return "openURL"
    case .networkClient: return "network.client"
    case .processSpawn(let tool): return Self.spawnPrefix + tool
    case .appOpen(let bundleID): return Self.appOpenPrefix + bundleID
    }
  }

  /// Tools that run whatever they are told: a shell, an interpreter, a
  /// launcher. Inside the sandbox that is no wider than the plugin itself,
  /// but the consent list says so instead of pretending it is "just git".
  public static let generalPurposeTools: Set<String> = [
    "sh", "bash", "zsh", "dash", "ksh", "csh", "tcsh", "fish",
    "python", "python3", "perl", "ruby", "node", "swift", "osascript", "lua", "php", "tclsh",
    "env", "xargs", "nohup", "nice", "caffeinate", "script", "expect", "make", "awk", "find",
  ]

  /// What the permission means, for the consent list in Settings ▸ Plugins.
  public var summary: String {
    switch self {
    case .selectionRead: return String(localized: "Sees the paths of the selected items")
    case .fileReadText:
      return String(localized: "Reads the text of selected files (up to 1 MB each)")
    case .openURL:
      return String(localized: "Opens web links and mail addresses in your browser or mail app")
    case .networkClient:
      return String(localized: "Connects to the internet from the processes it runs")
    case .processSpawn(let tool):
      if Self.generalPurposeTools.contains(tool) {
        return String(
          localized: "Runs \(tool), which can run any program — inside the plugin's sandbox")
      }
      return String(localized: "Runs \(tool) inside the plugin's sandbox")
    case .appOpen(let bundleID): return String(localized: "Opens the current folder in \(bundleID)")
    }
  }
}

public struct PluginManifest: Codable, Sendable, Equatable {
  public struct APIRange: Codable, Sendable, Equatable {
    public var min: String
    public var max: String
    public init(min: String, max: String) {
      self.min = min
      self.max = max
    }
  }

  public enum Runtime: String, Codable, Sendable { case javascript, process }

  public var id: String
  public var name: String
  public var version: String
  public var runtime: Runtime
  public var hostAPI: APIRange
  public var permissions: [String]  // raw; see `parsedPermissions`
  public var commands: [CommandDescriptor]
  public var columns: [ColumnSpec]
  public var entry: String  // main.js | executable name

  public init(
    id: String, name: String, version: String, runtime: Runtime,
    hostAPI: APIRange, permissions: [String] = [],
    commands: [CommandDescriptor] = [], columns: [ColumnSpec] = [],
    entry: String
  ) {
    self.id = id
    self.name = name
    self.version = version
    self.runtime = runtime
    self.hostAPI = hostAPI
    self.permissions = permissions
    self.commands = commands
    self.columns = columns
    self.entry = entry
  }

  private enum CodingKeys: String, CodingKey {
    case id, name, version, runtime, hostAPI, permissions, commands, columns, entry
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(String.self, forKey: .id)
    name = try c.decode(String.self, forKey: .name)
    version = try c.decode(String.self, forKey: .version)
    runtime = try c.decode(Runtime.self, forKey: .runtime)
    hostAPI = try c.decode(APIRange.self, forKey: .hostAPI)
    permissions = try c.decodeIfPresent([String].self, forKey: .permissions) ?? []
    commands = try c.decodeIfPresent([CommandDescriptor].self, forKey: .commands) ?? []
    columns = try c.decodeIfPresent([ColumnSpec].self, forKey: .columns) ?? []
    entry = try c.decode(String.self, forKey: .entry)
  }

  /// Permission strings the host does not understand. Non-empty → incompatible.
  public var unknownPermissions: [String] {
    permissions.filter { Permission(string: $0) == nil }
  }

  /// All permissions parsed, or nil when any string is unknown.
  public var parsedPermissions: [Permission]? {
    var result: [Permission] = []
    for raw in permissions {
      guard let permission = Permission(string: raw) else { return nil }
      result.append(permission)
    }
    return result
  }

  /// The entry must be a file directly inside the plugin folder: no path
  /// separators, no "..", so a manifest cannot point the host at /bin/sh.
  public var hasPlainEntryName: Bool {
    !entry.isEmpty && !entry.contains("/") && entry != "." && entry != ".."
  }

  /// Enabling a plugin is consent to exactly these permissions. The fingerprint
  /// is stored next to the enabled flag; a manifest update that changes the
  /// permissions invalidates the consent until the user enables it again.
  public var permissionFingerprint: String {
    permissions.sorted().joined(separator: "|")
  }

  /// Decodes `manifest.json` bytes. Throws on malformed JSON or missing required keys.
  public static func decode(_ data: Data) throws -> PluginManifest {
    try JSONDecoder().decode(PluginManifest.self, from: data)
  }
}

/// Implemented by JSPluginRuntime / ProcessPluginRuntime in PluginHost.
public protocol PluginRuntime: Sendable {
  func execute(_ command: CommandID, context: CommandContext) async throws
  func columnValues(
    _ column: ColumnID,
    paths: [String],
    context: CommandContext
  ) async throws -> [String: ColumnValue]
  func deactivate() async
  /// True when a timed-out call killed the worker and the next dispatch relaunches it
  /// (tier B). False means a hung call cannot be stopped (tier A) → unresponsive.
  var restartsAfterTimeout: Bool { get }
  /// False while the runtime is still starting (tier B: process launch +
  /// handshake). Calls made meanwhile get `startupAllowance` on top of their budget.
  var isReady: Bool { get }
  var startupAllowance: TimeInterval { get }
  /// True when the runtime runs one call at a time, in order (tier A's serial
  /// queue): the host then queues calls itself, so a call's timeout starts
  /// when it runs, not while it waits behind another one.
  var servesCallsInOrder: Bool { get }
}

extension PluginRuntime {
  public var restartsAfterTimeout: Bool { false }
  public var isReady: Bool { true }
  public var startupAllowance: TimeInterval { 0 }
  public var servesCallsInOrder: Bool { false }
}
