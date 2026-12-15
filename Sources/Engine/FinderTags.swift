import Foundation

/// Finder's seven colour tags by name. Lists show them as dots, so the
/// Tags column shows and sorts by the other, text tags only.
public enum FinderTags {
  public static let colourNames = ["Red", "Orange", "Yellow", "Green", "Blue", "Purple", "Gray"]

  /// Colour names match in any letter case ("red" written by a script is still red).
  public static func isColour(_ tag: String) -> Bool {
    colourNames.contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
  }

  public static func colourTags(_ tags: [String]) -> [String] { tags.filter(isColour) }

  public static func textTags(_ tags: [String]) -> [String] { tags.filter { !isColour($0) } }

  /// The sidebar's order: the seven colour tags in their fixed order (red to
  /// grey), then
  /// every other tag name A–Z, each once whatever its letter case.
  public static func sidebarOrder(known: [String]) -> [String] {
    var seen = Set(colourNames.map { $0.lowercased() })
    var text: [String] = []
    for tag in known {
      let name = tag.trimmingCharacters(in: .whitespaces)
      guard !name.isEmpty, seen.insert(name.lowercased()).inserted else { continue }
      text.append(name)
    }
    return colourNames + text.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
  }
}
