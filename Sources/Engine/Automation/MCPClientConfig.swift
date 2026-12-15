import Foundation

/// What Settings offers to copy: the entry an MCP client's configuration
/// file takes to start the helper, in the `mcpServers` form clients share.
public enum MCPClientConfig {
  public static let helperName = "ocelot-mcp"
  public static let serverName = "ocelot"

  public static func snippet(helperPath: String) -> String {
    let config: JSONValue = .object([
      "mcpServers": .object([serverName: .object(["command": .string(helperPath)])])
    ])
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    guard let data = try? encoder.encode(config), let text = String(data: data, encoding: .utf8)
    else { return "" }
    return text
  }
}
