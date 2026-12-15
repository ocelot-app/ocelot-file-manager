import Foundation

/// What an outside client (the `ocelot-mcp` helper) may ask the app, level 1:
/// read what is open and selected, open a folder, show or select items,
/// switch and close the front window's tabs.
/// Nothing here reads a file's contents or changes a file. Parsed on both
/// sides of the Apple Event: the helper to answer a bad call at once, the app
/// because any program the user allowed to control Ocelot can send the event.
public enum AutomationRequest: Equatable, Sendable {
  case getSelection
  case getFrontWindow
  case listWindows
  case openFolder(path: String)
  case navigate(path: String)
  case reveal(paths: [String])
  case select(paths: [String])
  /// Tabs are numbered from 1, leftmost first, as `get_front_window` lists them.
  case activateTab(number: Int)
  case closeTab(number: Int)

  public var tool: AutomationTool {
    switch self {
    case .getSelection: return .getSelection
    case .getFrontWindow: return .getFrontWindow
    case .listWindows: return .listWindows
    case .openFolder: return .openFolder
    case .navigate: return .navigate
    case .reveal: return .reveal
    case .select: return .select
    case .activateTab: return .activateTab
    case .closeTab: return .closeTab
    }
  }

  public var arguments: JSONValue {
    switch self {
    case .getSelection, .getFrontWindow, .listWindows: return .object([:])
    case .openFolder(let path), .navigate(let path): return .object(["path": .string(path)])
    case .reveal(let paths), .select(let paths):
      return .object(["paths": .array(paths.map(JSONValue.string))])
    case .activateTab(let number), .closeTab(let number):
      return .object(["tab": .number(Double(number))])
    }
  }

  /// A tool call as a client sends it. Unknown tools, unknown or missing
  /// arguments, wrong types and anything over the limits are refused.
  public static func parse(tool name: String, arguments: JSONValue?) throws -> AutomationRequest {
    guard let tool = AutomationTool(rawValue: name) else {
      throw AutomationInputError.unknownTool(String(name.prefix(AutomationLimits.maxNameEcho)))
    }
    let fields = try objectFields(arguments, allowed: tool.argumentNames)
    switch tool {
    case .getSelection: return .getSelection
    case .getFrontWindow: return .getFrontWindow
    case .listWindows: return .listWindows
    case .openFolder: return .openFolder(path: try path(fields["path"], named: "path"))
    case .navigate: return .navigate(path: try path(fields["path"], named: "path"))
    case .reveal: return .reveal(paths: try paths(fields["paths"]))
    case .select: return .select(paths: try paths(fields["paths"]))
    case .activateTab: return .activateTab(number: try tabNumber(fields["tab"]))
    case .closeTab: return .closeTab(number: try tabNumber(fields["tab"]))
    }
  }

  /// A whole number from 1 to the cap: JSON numbers are doubles, so 2.5,
  /// NaN or 1e300 must not turn into a tab.
  private static func tabNumber(_ value: JSONValue?) throws -> Int {
    guard case .number(let number) = value, let tab = Int(exactly: number),
      (1...AutomationLimits.maxTabNumber).contains(tab)
    else {
      throw AutomationInputError.invalid(
        "\"tab\" must be a tab number from 1 to \(AutomationLimits.maxTabNumber)")
    }
    return tab
  }

  private static func objectFields(_ value: JSONValue?, allowed: Set<String>) throws
    -> [String: JSONValue]
  {
    let fields: [String: JSONValue]
    switch value {
    case nil, .null: fields = [:]
    case .object(let object): fields = object
    default: throw AutomationInputError.invalid("arguments must be an object")
    }
    if let extra = fields.keys.sorted().first(where: { !allowed.contains($0) }) {
      let shown = String(extra.prefix(AutomationLimits.maxNameEcho))
      throw AutomationInputError.invalid("unknown argument \"\(shown)\"")
    }
    return fields
  }

  private static func paths(_ value: JSONValue?) throws -> [String] {
    guard case .array(let list) = value else {
      throw AutomationInputError.invalid("\"paths\" must be a list of paths")
    }
    guard !list.isEmpty, list.count <= AutomationLimits.maxPaths else {
      throw AutomationInputError.invalid(
        "\"paths\" takes 1 to \(AutomationLimits.maxPaths) paths")
    }
    return try list.map { try path($0, named: "paths") }
  }

  /// An absolute path or one starting with "~/", at most the system's path length.
  private static func path(_ value: JSONValue?, named name: String) throws -> String {
    guard case .string(let text) = value else {
      throw AutomationInputError.invalid("\"\(name)\" must be a path")
    }
    guard text.utf8.count <= AutomationLimits.maxPathBytes else {
      throw AutomationInputError.invalid(
        "a path is longer than \(AutomationLimits.maxPathBytes) bytes")
    }
    guard !text.contains("\0"), text.hasPrefix("/") || text == "~" || text.hasPrefix("~/") else {
      throw AutomationInputError.invalid("paths must be absolute, like /Users/someone/Documents")
    }
    return text
  }
}

public enum AutomationTool: String, CaseIterable, Sendable {
  case getSelection = "get_selection"
  case getFrontWindow = "get_front_window"
  case listWindows = "list_windows"
  case openFolder = "open_folder"
  case navigate
  case reveal
  case select
  case activateTab = "activate_tab"
  case closeTab = "close_tab"

  var argumentNames: Set<String> {
    switch self {
    case .getSelection, .getFrontWindow, .listWindows: return []
    case .openFolder, .navigate: return ["path"]
    case .reveal, .select: return ["paths"]
    case .activateTab, .closeTab: return ["tab"]
    }
  }

  /// Only reads: the app's state, never a file.
  public var isReadOnly: Bool {
    switch self {
    case .getSelection, .getFrontWindow, .listWindows: return true
    case .openFolder, .navigate, .reveal, .select, .activateTab, .closeTab: return false
    }
  }

  /// Takes away something the user had open (a tab and its history); files are never touched.
  public var isDestructive: Bool { self == .closeTab }

  /// Asking twice leaves things as asking once did.
  public var isIdempotent: Bool {
    switch self {
    case .getSelection, .getFrontWindow, .listWindows, .navigate, .select, .activateTab:
      return true
    case .openFolder, .reveal, .closeTab: return false
    }
  }
}

public enum AutomationInputError: Error, Equatable, Sendable {
  case unknownTool(String)
  case invalid(String)

  public var message: String {
    switch self {
    case .unknownTool(let name): return "Unknown tool \"\(name)\"."
    case .invalid(let detail): return "Invalid arguments: \(detail)."
    }
  }
}

/// Caps on what crosses the boundary in either direction.
public enum AutomationLimits {
  /// The system's MAXPATHLEN: a longer path cannot be opened anyway.
  public static let maxPathBytes = 1_024
  /// Paths one call may name: enough for any selection a person makes by hand.
  public static let maxPaths = 100
  /// Items an answer lists (the selection); the count says how many there were.
  public static let maxListedItems = 200
  /// Windows and tabs an answer lists.
  public static let maxListedWindows = 50
  public static let maxListedTabs = 50
  /// The highest tab number a call may name: far more tabs than any window
  /// holds, so a bigger number can only be a mistake.
  public static let maxTabNumber = 1_000
  /// One request line from the client: `maxPaths` paths of `maxPathBytes`,
  /// every byte escaped as \uXXXX, fit with room to spare.
  public static let maxRequestBytes = 1_048_576
  /// One answer from the app; the listing caps above keep real answers far below it.
  public static let maxReplyBytes = 1_048_576
  /// How much of a client-supplied name an error message repeats.
  static let maxNameEcho = 64
}
