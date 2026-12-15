import AppKit
import Foundation

/// AppKit notification names re-exported so Features can observe them with
/// Foundation's NotificationCenter and no AppKit import.
enum AppLifecycle {
  static let didBecomeActive = NSApplication.didBecomeActiveNotification
  static let willTerminate = NSApplication.willTerminateNotification
  static let volumesDidChange = Notification.Name("dev.ocelot.volumesDidChange")
  /// Files were written, moved or deleted here: the sidebar re-reads free space.
  static let diskSpaceMayHaveChanged = Notification.Name("dev.ocelot.diskSpaceMayHaveChanged")

  /// Re-posts NSWorkspace mount/unmount events as `volumesDidChange`.
  static func startVolumeObservation() {
    let center = NSWorkspace.shared.notificationCenter
    for name in [
      NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
      NSWorkspace.didRenameVolumeNotification,
    ] {
      center.addObserver(forName: name, object: nil, queue: .main) { _ in
        NotificationCenter.default.post(name: volumesDidChange, object: nil)
      }
    }
  }
}
