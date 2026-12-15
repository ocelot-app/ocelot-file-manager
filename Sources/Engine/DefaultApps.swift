import Foundation

public enum DefaultAppError: Error, Equatable {
  /// The user said no to the system's confirmation: nothing changed.
  case declined
  /// The system did not answer in time or refused.
  case failed(String)
}

/// The system's default app per type, behind a seam: Engine has
/// no NSWorkspace, the app installs the real store, tests a fake (so no test
/// ever changes this Mac's settings). Types are uniform type identifiers, as
/// Launch Services files them. Calls block; never on the main actor.
public protocol DefaultAppStore: Sendable {
  /// The app that opens files of `type` now.
  func current(forType type: String) -> URL?
  func set(_ app: URL, forType type: String) throws
}
