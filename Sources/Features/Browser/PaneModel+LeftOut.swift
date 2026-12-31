import Foundation

/// An extraction that succeeded without some of the archive's items says
/// which: the archive may be deleted next.
extension PaneModel {
  func reportLeftOut(_ left: LeftOutItems) {
    guard let message = Self.leftOutMessage(left) else { return }
    // Several archives may be extracted in one go: each has its own list.
    alertMessage = [alertMessage, message].compactMap { $0 }.joined(separator: "\n\n")
  }

  static func leftOutMessage(_ left: LeftOutItems) -> String? {
    var parts: [String] = []
    if !left.links.isEmpty {
      parts.append(
        String(localized: "Links in the archive were not extracted (\(left.links.count)):")
          + names(left.links))
    }
    if !left.devices.isEmpty {
      parts.append(
        String(
          localized: "Pipes and devices in the archive were not extracted (\(left.devices.count)):")
          + names(left.devices))
    }
    if !left.unsafeNames.isEmpty {
      parts.append(
        String(
          localized:
            "Items whose names lead out of the archive were not extracted (\(left.unsafeNames.count)):"
        ) + names(left.unsafeNames))
    }
    return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
  }

  /// An alert has room for a few names; the count in the text says how many
  /// there are.
  private static let namesShown = 5

  private static func names(_ paths: [String]) -> String {
    let shown = paths.prefix(namesShown).map { "\n" + NameDirection.isolated($0) }.joined()
    return paths.count > namesShown ? shown + "\n…" : shown
  }
}
