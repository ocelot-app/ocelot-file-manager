import Foundation

@MainActor
extension SpaceShortfall {
  /// The alert when a copy or an extraction does not fit: which disk, how
  /// much it needs and how much there is.
  var message: String {
    let needed = Formatters.byteCount(needed)
    let available = Formatters.byteCount(available)
    guard let volumeName else {
      return String(
        localized:
          "There isn’t enough space on the destination disk. This needs \(needed), and \(available) is available."
      )
    }
    let name = NameDirection.isolated(volumeName)
    return String(
      localized:
        "There isn’t enough space on “\(name)”. This needs \(needed), and \(available) is available."
    )
  }
}
