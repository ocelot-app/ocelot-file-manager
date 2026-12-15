import Foundation

/// A plugin's own key-value store: `storage.json` in its data
/// folder, strings only, with caps on every dimension so a plugin cannot fill
/// the disk or make the host hold a large graph. One instance per plugin,
/// used on the plugin's queue only; the file is replaced atomically.
///
/// The data folder is also writable by the tools the plugin spawns, so the
/// file name is reserved for the store: a tool writing it concurrently loses
/// (the next `set` replaces the file from the host's copy). A damaged file
/// starts the store empty and is replaced on the next write.
final class PluginStorage {
  static let fileName = "storage.json"
  /// A key names a setting, not a document.
  static let maxKeyLength = 256
  /// A value is a small JSON document at most; files go to the data folder.
  static let maxValueBytes = 64 * 1_024
  static let maxKeys = 1_000
  /// The whole store stays small enough to load and save whole on every write.
  static let maxFileBytes = 1_024 * 1_024

  enum Failure: Error, Equatable {
    case invalidKey
    case valueTooLarge
    case full
    case ioFailed(String)

    var message: String {
      switch self {
      case .invalidKey:
        return
          "storage: a key is 1…\(PluginStorage.maxKeyLength) characters without control characters"
      case .valueTooLarge: return "storage: a value is at most \(PluginStorage.maxValueBytes) bytes"
      case .full:
        return
          "storage: at most \(PluginStorage.maxKeys) keys and \(PluginStorage.maxFileBytes) bytes in all"
      case .ioFailed(let reason): return "storage: \(reason)"
      }
    }
  }

  let fileURL: URL
  private var loaded: [String: String]?
  /// Logged once per instance so a damaged file is reported, not repeated per read.
  var onDamagedFile: ((String) -> Void)?

  init(dataFolder: URL) {
    fileURL = dataFolder.appendingPathComponent(Self.fileName)
  }

  static func isValidKey(_ key: String) -> Bool {
    guard !key.isEmpty, key.count <= maxKeyLength else { return false }
    return key.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7F }
  }

  func get(_ key: String) -> String? {
    guard Self.isValidKey(key) else { return nil }
    return values()[key]
  }

  func keys() -> [String] { values().keys.sorted() }

  func set(_ key: String, _ value: String) throws {
    guard Self.isValidKey(key) else { throw Failure.invalidKey }
    guard value.utf8.count <= Self.maxValueBytes else { throw Failure.valueTooLarge }
    var updated = values()
    let isNew = updated[key] == nil
    guard !isNew || updated.count < Self.maxKeys else { throw Failure.full }
    updated[key] = value
    try save(updated)
  }

  func remove(_ key: String) throws {
    guard Self.isValidKey(key) else { throw Failure.invalidKey }
    var updated = values()
    guard updated.removeValue(forKey: key) != nil else { return }
    try save(updated)
  }

  private func values() -> [String: String] {
    if let loaded { return loaded }
    let read = load()
    loaded = read
    return read
  }

  /// Empty when there is no file; empty (and reported) when it is damaged or oversized.
  private func load() -> [String: String] {
    guard let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
      size.isRegularFile == true
    else {
      return [:]
    }
    guard (size.fileSize ?? 0) <= Self.maxFileBytes, let data = try? Data(contentsOf: fileURL),
      let decoded = try? JSONDecoder().decode([String: String].self, from: data)
    else {
      onDamagedFile?(
        "\(Self.fileName) is damaged or too large; starting empty (it is replaced on the next write)"
      )
      return [:]
    }
    return decoded
  }

  private func save(_ updated: [String: String]) throws {
    let data: Data
    do { data = try JSONEncoder().encode(updated) } catch {
      throw Failure.ioFailed(error.localizedDescription)
    }
    guard data.count <= Self.maxFileBytes else { throw Failure.full }
    do {
      try FileManager.default.createDirectory(
        at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: fileURL, options: .atomic)
    } catch {
      throw Failure.ioFailed(error.localizedDescription)
    }
    loaded = updated
  }
}
