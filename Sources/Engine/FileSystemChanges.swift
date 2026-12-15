import Foundation

/// Pure helpers for FSEvents batches (the stream itself lives in Services):
/// where to start reading history, and how a reported path maps onto the
/// paths panes show.
public enum FileSystemChanges {
  /// FSEvents reports physical paths ("/private/var/…", "/System/Volumes/Data/…",
  /// with a trailing slash); panes show "/var/…", "/Users/…". Every spelling
  /// a pane might have used is returned so each can be invalidated.
  public static func aliases(of reported: String) -> [String] {
    var path = reported
    while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
    var result = [path]
    let firmlinkRoot = "/System/Volumes/Data"
    if path.hasPrefix(firmlinkRoot + "/") {
      result.append(String(path.dropFirst(firmlinkRoot.count)))
    }
    for short in ["/var", "/tmp", "/etc"]
    where path == "/private" + short || path.hasPrefix("/private" + short + "/") {
      result.append(String(path.dropFirst("/private".count)))
    }
    return result
  }

  /// Where the stream starts at launch.
  public enum StartPoint: Equatable {
    /// Replay what happened while Ocelot was not running, from this event on.
    case resume(from: UInt64)
    /// No usable history (first run, another boot volume, a reset event
    /// database): forget every stored size and listen from now on.
    case forgetEverything
  }

  /// Bookkeeping keys in the cache database's `meta` table.
  public enum Key {
    public static let lastEventID = "fsevents.lastEventID"
    public static let volumeUUID = "fsevents.volumeUUID"
  }

  public static func startPoint(
    storedEventID: String?, storedVolume: String?, currentVolume: String?
  ) -> StartPoint {
    guard let storedEventID, let id = UInt64(storedEventID), id > 0,
      let storedVolume, let currentVolume, storedVolume == currentVolume
    else { return .forgetEverything }
    return .resume(from: id)
  }
}
