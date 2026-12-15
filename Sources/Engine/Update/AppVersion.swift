import Foundation

/// A release's version, "0.9.1": one to four numbers separated by dots,
/// compared number by number, so "0.10" is newer than "0.9" and "1.0" equals
/// "1.0.0". Anything else is not a version: the text may come from a feed.
public struct AppVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
  static let maxComponents = 4
  /// A version's number has a few digits; more could not be compared as `Int`.
  static let maxDigits = 6

  /// The version as it was written.
  public let description: String
  /// The numbers without trailing zeros, so equal versions have equal numbers.
  private let numbers: [Int]

  public init?(_ text: String) {
    let parts = text.split(separator: ".", omittingEmptySubsequences: false)
    guard (1...Self.maxComponents).contains(parts.count) else { return nil }
    var numbers: [Int] = []
    for part in parts {
      guard (1...Self.maxDigits).contains(part.count),
        part.allSatisfy({ ("0"..."9").contains($0) }), let number = Int(part)
      else { return nil }
      numbers.append(number)
    }
    while numbers.last == 0 { numbers.removeLast() }
    self.numbers = numbers
    description = text
  }

  public init(_ system: OperatingSystemVersion) {
    let numbers = [system.majorVersion, system.minorVersion, system.patchVersion]
    description = numbers.map(String.init).joined(separator: ".")
    var significant = numbers
    while significant.last == 0 { significant.removeLast() }
    self.numbers = significant
  }

  public static func == (lhs: AppVersion, rhs: AppVersion) -> Bool { lhs.numbers == rhs.numbers }

  public func hash(into hasher: inout Hasher) { hasher.combine(numbers) }

  public static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
    lhs.numbers.lexicographicallyPrecedes(rhs.numbers)
  }
}
