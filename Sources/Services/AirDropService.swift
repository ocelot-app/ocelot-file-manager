import AppKit

/// Sends files with AirDrop through the system's own sheet (the devices
/// nearby, the progress, the answer): no public API lists AirDrop devices,
/// so Ocelot hands the files over and the system does the rest. Receiving
/// is the system's too (files land in Downloads).
@MainActor
enum AirDropService {
  enum Outcome { case sent, unavailable, itemsRefused }

  static func send(_ urls: [URL]) -> Outcome {
    guard let service = NSSharingService(named: .sendViaAirDrop),
      service.canPerform(withItems: nil)
    else { return .unavailable }
    guard !urls.isEmpty, service.canPerform(withItems: urls) else { return .itemsRefused }
    service.perform(withItems: urls)
    return .sent
  }
}
