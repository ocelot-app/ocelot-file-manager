import AppKit

/// Sends files with AirDrop through the system's own sheet (the devices
/// nearby, the progress, the answer): no public API lists AirDrop devices,
/// so Ocelot hands the files over and the system does the rest. Receiving
/// is the system's too (files land in Downloads).
@MainActor
enum AirDropService {
  /// False when AirDrop is not available here or cannot take these items.
  @discardableResult
  static func send(_ urls: [URL]) -> Bool {
    guard !urls.isEmpty, let service = NSSharingService(named: .sendViaAirDrop),
      service.canPerform(withItems: urls)
    else {
      return false
    }
    service.perform(withItems: urls)
    return true
  }
}
