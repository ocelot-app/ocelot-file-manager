import AppKit

extension ScriptingContext {
  /// Script errors with AppleScript's own numbers, so scripts can `on error number`.
  enum Failure: Error, Equatable {
    /// errAENoSuchObject: a path that does not exist.
    case noSuchItems([String])
    /// errAENoSuchObject: a reference to an item or window that is not there.
    case noSuchObject
    /// errAENoSuchObject: `select` of items the front window does not show.
    case notInFrontWindow([String])
    /// errAEWrongDataType: not a file on disk, or too many.
    case badInput(String)
    /// errAEEventFailed: nothing to act on (no window open, the disk too slow).
    case nothingToActOn(String)
    /// errAEEventFailed: an event arrived before the app finished starting.
    case notReady

    /// errAEEventFailed: the number for any failure without a more precise one.
    static let eventFailed = -10_000

    var number: Int {
      switch self {
      case .noSuchItems, .noSuchObject, .notInFrontWindow: return -1_728
      case .badInput: return -1_703
      case .nothingToActOn, .notReady: return Self.eventFailed
      }
    }

    var message: String {
      switch self {
      case .noSuchItems(let paths):
        return String(localized: "No such item: \(Self.shortList(paths))")
      case .noSuchObject:
        return String(localized: "The script names an item or window that does not exist.")
      case .notInFrontWindow(let paths):
        return String(
          localized:
            "Not in the folder the front window shows: \(Self.shortList(paths)). Use reveal to show items elsewhere."
        )
      case .badInput(let detail): return detail
      case .nothingToActOn(let detail): return detail
      case .notReady: return String(localized: "Ocelot is not ready yet.")
      }
    }

    private static func shortList(_ paths: [String]) -> String {
      paths.prefix(3).joined(separator: ", ")
    }

    /// Any error as a script error: the disk's own failures in plain words.
    static func from(_ error: Error) -> Failure {
      if let failure = error as? Failure { return failure }
      if case FileSystemError.timedOut(let path) = error {
        return .nothingToActOn(String(localized: "The disk did not answer in time: \(path)"))
      }
      if case ScriptFileSystem.Failure.tooManyItems(let path) = error {
        return .badInput(
          String(
            localized:
              "\(path) holds more than \(ScriptFileSystem.maxListedItems) items, too many to list to a script."
          ))
      }
      return .nothingToActOn(error.localizedDescription)
    }
  }
}

extension NSScriptCommand {
  /// Reports `error` to the script with AppleScript's number for it.
  @MainActor
  func setScriptError(_ error: Error) {
    let failure = ScriptingContext.Failure.from(error)
    scriptErrorNumber = failure.number
    scriptErrorString = failure.message
  }
}
