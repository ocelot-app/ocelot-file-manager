import Foundation

/// The tools `tools/list` describes: names and argument schemas match
/// `AutomationRequest.parse`, which is what actually decides.
enum MCPToolCatalog {
  static let instructions = """
    Ocelot File Manager is the user's file manager. These tools see which folders \
    the user has open in it and which items are selected, and can open a folder, \
    show items or select them, and switch or close the front window's tabs. To show \
    several folders at once, open each with open_folder. They never read, change, \
    move or delete files.
    """

  static var tools: [JSONValue] { AutomationTool.allCases.map(definition) }

  private static func definition(_ tool: AutomationTool) -> JSONValue {
    .object([
      "name": .string(tool.rawValue),
      "title": .string(title(tool)),
      "description": .string(description(tool)),
      "inputSchema": schema(tool),
      "annotations": .object([
        "readOnlyHint": .bool(tool.isReadOnly), "destructiveHint": .bool(tool.isDestructive),
        "idempotentHint": .bool(tool.isIdempotent),
        "openWorldHint": .bool(false),
      ]),
    ])
  }

  private static func title(_ tool: AutomationTool) -> String {
    switch tool {
    case .getSelection: return "Get Selection"
    case .getFrontWindow: return "Get Front Window"
    case .listWindows: return "List Windows"
    case .openFolder: return "Open Folder"
    case .navigate: return "Go to Folder"
    case .reveal: return "Reveal Items"
    case .select: return "Select Items"
    case .activateTab: return "Switch Tab"
    case .closeTab: return "Close Tab"
    }
  }

  private static func description(_ tool: AutomationTool) -> String {
    let limit = AutomationLimits.maxListedItems
    switch tool {
    case .getSelection:
      return """
        The items selected in the front Ocelot window: path, name, kind, size and \
        modification date (at most \(limit); "count" says how many there are). Never file contents.
        """
    case .getFrontWindow:
      return """
        The folder the front Ocelot window shows, its view, how many items are selected, \
        and its tabs: each with its number (1 is the leftmost), its folder and whether it is active.
        """
    case .listWindows:
      return
        "Every open Ocelot window, front first: the folder each shows, its view and its number of tabs."
    case .openFolder:
      return """
        Opens a folder in a new tab of the front Ocelot window, or in a new window when none is open. \
        Answers with the front window, as get_front_window does.
        """
    case .navigate:
      return """
        Shows a folder in the active tab of the front Ocelot window instead of opening a new tab; \
        Back returns to the previous folder. Answers with the front window.
        """
    case .reveal:
      return "Shows files or folders selected in their folder, in a new tab."
    case .select:
      return "Selects items of the folder the front Ocelot window shows."
    case .activateTab:
      return "Makes a tab of the front Ocelot window the active one. Answers with the front window."
    case .closeTab:
      return """
        Closes a tab of the front Ocelot window; the window's last tab stays open. \
        Tabs after it move up by one. Answers with the front window.
        """
    }
  }

  private static func schema(_ tool: AutomationTool) -> JSONValue {
    let path: JSONValue = .object([
      "type": .string("string"), "maxLength": .number(Double(AutomationLimits.maxPathBytes)),
      "description": .string("An absolute path, or one starting with ~/"),
    ])
    let tab: JSONValue = .object([
      "type": .string("integer"), "minimum": .number(1),
      "maximum": .number(Double(AutomationLimits.maxTabNumber)),
      "description": .string("The tab's number in the front window: 1 is the leftmost"),
    ])
    var properties: [String: JSONValue] = [:]
    switch tool {
    case .getSelection, .getFrontWindow, .listWindows: break
    case .openFolder, .navigate: properties["path"] = path
    case .activateTab, .closeTab: properties["tab"] = tab
    case .reveal, .select:
      properties["paths"] = .object([
        "type": .string("array"), "items": path, "minItems": .number(1),
        "maxItems": .number(Double(AutomationLimits.maxPaths)),
      ])
    }
    return .object([
      "type": .string("object"), "properties": .object(properties),
      "required": .array(properties.keys.sorted().map(JSONValue.string)),
      "additionalProperties": .bool(false),
    ])
  }
}
