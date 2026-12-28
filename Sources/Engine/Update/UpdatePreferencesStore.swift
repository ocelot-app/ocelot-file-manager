import Foundation

/// What the updater remembers between launches: whether it checks by itself,
/// when it last did, and which version ran last.
public struct UpdatePreferences: Codable, Equatable, Sendable {
  public var checksAutomatically = true
  public var lastCheck: Date?
  /// As the app states it; nil in a file written before 0.3.1.
  public var lastRunVersion: String?

  public init(
    checksAutomatically: Bool = true, lastCheck: Date? = nil, lastRunVersion: String? = nil
  ) {
    self.checksAutomatically = checksAutomatically
    self.lastCheck = lastCheck
    self.lastRunVersion = lastRunVersion
  }

  /// Whether the last version that ran is older than `current`. Without a
  /// record of it, a check that happened tells an earlier version from a
  /// first launch: no copy checks before it has run for a while.
  public func isUpdate(to current: AppVersion) -> Bool {
    guard let last = lastRunVersion.flatMap(AppVersion.init) else { return lastCheck != nil }
    return last < current
  }

  /// Whether a check is owed: none yet, or the last one is `interval` old. A
  /// date in the future is not a check that happened, so it does not count.
  public func isCheckDue(now: Date, interval: TimeInterval) -> Bool {
    guard let lastCheck, lastCheck <= now else { return true }
    return now.timeIntervalSince(lastCheck) >= interval
  }
}

/// A file in the data folder, never UserDefaults: preferences are written
/// through a system service that a sandboxed plugin reaches even when its
/// file writes are denied, so a plugin could switch the checks off and keep
/// an old version in place. No plugin may write the data folder itself.
public actor UpdatePreferencesStore {
  public static let fileName = "updates.json"
  /// The file holds a flag, a date and a version; anything larger is not ours.
  static let maxBytes = 4_096

  private let fileURL: URL
  /// What the file says, read once; nil until then.
  private var cached: UpdatePreferences?

  public init(dataFolder: URL) {
    fileURL = dataFolder.appendingPathComponent(Self.fileName)
  }

  /// The defaults when the file is missing, oversized or damaged: a broken
  /// file leaves the checks on, never off.
  public func load() -> UpdatePreferences {
    if let cached { return cached }
    let preferences = read()
    cached = preferences
    return preferences
  }

  public func save(_ preferences: UpdatePreferences) throws {
    let data = try JSONEncoder().encode(preferences)
    try FileManager.default.createDirectory(
      at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: fileURL, options: .atomic)
    cached = preferences
  }

  private func read() -> UpdatePreferences {
    guard let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
      size <= Self.maxBytes, let data = try? Data(contentsOf: fileURL),
      let saved = try? JSONDecoder().decode(UpdatePreferences.self, from: data)
    else { return UpdatePreferences() }
    return saved
  }
}
