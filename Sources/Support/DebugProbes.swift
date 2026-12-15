import Foundation

/// Launch arguments for headless checks (`-OcelotStartPath /dir`,
/// `-OcelotDebugClicks YES`, `-OcelotOpenAtLaunch /dir`, …). Every accessor is a no-op in release builds,
/// so production code reads them without `#if DEBUG` of its own.
enum DebugProbes {
  /// `-OcelotStartPath`: the first window opens here instead of Home and the
  /// saved session is not restored (probes hook the start pane). An archive
  /// file opens inside the archive.
  static var startPath: URL? {
    #if DEBUG
      guard let typed = string("OcelotStartPath") else { return nil }
      if let archive = FSAccess.fileURL(fromTyped: typed),
        ArchiveFormat.isSupportedArchive(
          name: archive.lastPathComponent, contentTypeIdentifier: nil)
      {
        return ArchiveURL.root(of: archive)
      }
      guard let url = FSAccess.directoryURL(fromTyped: typed), FSAccess.isReadableDirectory(url)
      else { return nil }
      return url
    #else
      return nil
    #endif
  }

  /// `-OcelotDebugClicks`: stderr timeline of click → selection → highlight,
  /// plus window/launch diagnostics.
  static var logsClicks: Bool {
    #if DEBUG
      return UserDefaults.standard.bool(forKey: "OcelotDebugClicks")
    #else
      return false
    #endif
  }

  static func string(_ key: String) -> String? {
    #if DEBUG
      return UserDefaults.standard.string(forKey: key)
    #else
      return nil
    #endif
  }

  static func seconds(_ key: String) -> TimeInterval {
    #if DEBUG
      return UserDefaults.standard.double(forKey: key)
    #else
      return 0
    #endif
  }

  /// Unbuffered stderr line (stdout is swallowed by `open`); only with `-OcelotDebugClicks`.
  static func log(_ text: String) {
    guard logsClicks else { return }
    FileHandle.standardError.write(Data((text + "\n").utf8))
  }

  #if DEBUG
    nonisolated(unsafe) private static var clickStamp: CFAbsoluteTime = 0
  #endif

  /// Click timeline: "click" resets the clock, later marks print their delay.
  static func mark(_ label: String) {
    #if DEBUG
      guard logsClicks else { return }
      let now = CFAbsoluteTimeGetCurrent()
      if label == "click" { clickStamp = now }
      let delta = clickStamp == 0 ? 0 : (now - clickStamp) * 1000
      FileHandle.standardError.write(
        Data(String(format: "OcelotClick %@ +%.1f ms\n", label, delta).utf8))
    #endif
  }
}
