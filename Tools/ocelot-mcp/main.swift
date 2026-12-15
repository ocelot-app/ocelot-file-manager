import Foundation

// ocelot-mcp: the Model Context Protocol server an MCP client starts over
// stdio. Each tool call becomes one private Apple Event to the running app;
// the answers go back as JSON-RPC lines on stdout. Diagnostics go to stderr:
// stdout carries protocol messages only.

/// The app this helper lives in (Contents/MacOS of its bundle), else the release id.
let bundleIdentifier = Bundle.main.bundleIdentifier ?? AppIdentity.releaseBundleID
let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
let client = AppleEventClient(bundleIdentifier: bundleIdentifier)
let server = MCPServer(appVersion: appVersion) { client.send($0) }
var reader = MCPLineReader()
let output = FileHandle.standardOutput

// The loop ends when the client closes stdin (the session is over) or the pipe fails.
while let chunk = MCPInput.nextChunk(from: FileHandle.standardInput.fileDescriptor) {
  for line in reader.append(chunk) {
    switch line {
    case .message(let message):
      if let answer = server.handle(message) { output.write(answer) }
    case .oversized:
      output.write(MCPServer.oversizedRequestAnswer)
    }
  }
}
