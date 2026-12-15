import Foundation

/// Whether AI assistants (the `ocelot-mcp` helper's event) may use Ocelot:
/// off until the user turns it on. A file in the data folder, never
/// UserDefaults: preferences are written through a system service that a
/// sandboxed plugin reaches even when its file writes are denied, so a
/// plugin could switch assistants on. No plugin may write the data folder
/// itself (their folders are `PluginData/<id>`).
public actor AutomationAccessStore {
  public static let fileName = "ai-assistants.json"
  /// The file holds one flag; anything larger is not ours.
  static let maxBytes = 4_096

  private struct Saved: Codable {
    var allowed: Bool
  }

  private let fileURL: URL
  /// What the file says, read once; nil until then.
  private var cached: Bool?
  /// The newest change written: a change that arrives after a newer one is dropped.
  private var appliedGeneration = 0

  public init(dataFolder: URL) {
    fileURL = dataFolder.appendingPathComponent(Self.fileName)
  }

  /// False when the file is missing, oversized or damaged: a broken file
  /// keeps assistants out, never lets them in.
  public func isAllowed() -> Bool {
    if let cached { return cached }
    let allowed = read()
    cached = allowed
    return allowed
  }

  /// `generation` grows with every change the user makes, so of two
  /// changes that reach here out of order the newer one stays.
  public func setAllowed(_ allowed: Bool, generation: Int) throws {
    guard generation > appliedGeneration else { return }
    appliedGeneration = generation
    let data = try JSONEncoder().encode(Saved(allowed: allowed))
    try FileManager.default.createDirectory(
      at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: fileURL, options: .atomic)
    cached = allowed
  }

  private func read() -> Bool {
    guard let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
      size <= Self.maxBytes, let data = try? Data(contentsOf: fileURL),
      let saved = try? JSONDecoder().decode(Saved.self, from: data)
    else { return false }
    return saved.allowed
  }
}
