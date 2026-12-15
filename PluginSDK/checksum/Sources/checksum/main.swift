// Ocelot tier-B reference plugin: JSON-RPC over stdin/stdout, LSP framing.
// Build: `swift build -c release`, then copy `.build/release/checksum` next to manifest.json.
import CryptoKit
import Foundation

// MARK: - Framing (same contract as Engine/Extension/PluginRPC.swift)

var buffer = Data()
let input = FileHandle.standardInput
let output = FileHandle.standardOutput

func send(_ object: [String: Any]) {
  guard let body = try? JSONSerialization.data(withJSONObject: object) else { return }
  var frame = Data("Content-Length: \(body.count)\r\n\r\n".utf8)
  frame.append(body)
  try? output.write(contentsOf: frame)
}

func respond(id: Any, result: Any?, error: String? = nil) {
  var message: [String: Any] = ["id": id, "result": result ?? NSNull()]
  if let error { message["error"] = error }
  send(message)
}

func notify(_ title: String, _ body: String) {
  send(["method": "notify", "params": ["title": title, "body": body]])
}

func log(_ level: String, _ message: String) {
  send(["method": "log", "params": ["level": level, "message": message]])
}

func nextMessage() -> [String: Any]? {
  while true {
    if let separator = buffer.range(of: Data("\r\n\r\n".utf8)) {
      let header = String(decoding: buffer[..<separator.lowerBound], as: UTF8.self)
      let length =
        header.split(separator: "\n")
        .compactMap { line -> Int? in
          let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
          return t.hasPrefix("Content-Length:")
            ? Int(t.dropFirst("Content-Length:".count).trimmingCharacters(in: .whitespaces)) : nil
        }.first ?? 0
      let start = separator.upperBound
      if buffer.count - start >= length {
        let body = buffer[start..<start + length]
        buffer.removeSubrange(..<(start + length))
        return (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
      }
    }
    let chunk = input.availableData
    if chunk.isEmpty { return nil }  // EOF: host went away
    buffer.append(chunk)
  }
}

// MARK: - Handlers

func sha256(of path: String) -> String? {
  guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
  defer { try? handle.close() }
  var hasher = SHA256()
  while let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty {
    hasher.update(data: chunk)
  }
  return hasher.finalize().map { String(format: "%02x", $0) }.joined()
}

while let message = nextMessage() {
  let method = message["method"] as? String ?? ""
  let id = message["id"]
  let params = message["params"] as? [String: Any] ?? [:]
  switch method {
  case "initialize":
    log("info", "checksum plugin ready, host API \(params["hostAPIVersion"] ?? "?")")
    respond(id: id ?? NSNull(), result: ["name": "checksum", "version": "1.0.0"])
  case "execute":
    let context = params["context"] as? [String: Any] ?? [:]
    let paths = context["selectionPaths"] as? [String] ?? []
    let lines = paths.map { path -> String in
      let name = (path as NSString).lastPathComponent
      return "\(name): \(sha256(of: path) ?? "unreadable")"
    }
    notify("SHA-256", lines.isEmpty ? "Nothing selected." : lines.joined(separator: "\n"))
    respond(id: id ?? NSNull(), result: nil)
  case "columnValues":
    respond(id: id ?? NSNull(), result: [String: Any]())
  case "shutdown":
    exit(0)
  default:
    if let id { respond(id: id, result: nil, error: "unknown method \(method)") }
  }
}
