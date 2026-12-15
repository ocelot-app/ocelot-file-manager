import Foundation

/// Host API version as "major.minor". Manifests may abbreviate to a bare major ("1").
public struct HostAPIVersion: Comparable, Sendable, CustomStringConvertible {
  /// 0.9: the API as the first release ships it. Below 1.0 it may still
  /// change incompatibly; additions bump the minor, a break the major.
  public static let current = HostAPIVersion(major: 0, minor: 9)
  public let major: Int
  public let minor: Int

  public init(major: Int, minor: Int) {
    self.major = major
    self.minor = minor
  }

  /// Accepts "1" (minor 0) or "1.2". Anything else — empty, non-numeric, a patch
  /// component — is rejected rather than silently truncated.
  public init?(_ string: String) {
    let components = string.split(separator: ".", omittingEmptySubsequences: false)
    guard components.count == 1 || components.count == 2 else { return nil }
    guard let major = Int(components[0]) else { return nil }
    let minor: Int
    if components.count == 2 {
      guard let parsed = Int(components[1]) else { return nil }
      minor = parsed
    } else {
      minor = 0
    }
    self.init(major: major, minor: minor)
  }

  public var description: String { "\(major).\(minor)" }

  public static func < (lhs: HostAPIVersion, rhs: HostAPIVersion) -> Bool {
    (lhs.major, lhs.minor) < (rhs.major, rhs.minor)
  }

  /// `min` is inclusive. `max` written as a bare major ("1") means "any 1.x";
  /// written with a minor ("1.0") it is that exact minor and below.
  public static func range(_ range: PluginManifest.APIRange, contains version: HostAPIVersion)
    -> Bool
  {
    guard let lowest = HostAPIVersion(range.min), let highest = HostAPIVersion(range.max) else {
      return false
    }
    let maxIsBareMajor = !range.max.contains(".")
    let highestAllowed =
      maxIsBareMajor ? HostAPIVersion(major: highest.major, minor: Int.max) : highest
    return version >= lowest && version <= highestAllowed
  }
}
