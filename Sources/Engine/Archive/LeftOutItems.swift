import Foundation

/// What an extraction left in the archive although it succeeded. The user
/// must hear of it: an archive is often deleted once it is extracted.
public struct LeftOutItems: Equatable, Sendable {
  /// Paths of symbolic and hard links.
  public var links: [String] = []
  /// Paths of pipes, sockets and devices.
  public var devices: [String] = []
  /// Names that lead out of the archive or cannot name a file.
  public var unsafeNames: [String] = []

  public var isEmpty: Bool { links.isEmpty && devices.isEmpty && unsafeNames.isEmpty }

  public init() {}

  init(among entries: [ArchiveEntry]) {
    for entry in entries where !entry.isDirectory {
      switch entry.special {
      case .link: links.append(entry.path)
      case .device: devices.append(entry.path)
      case nil: break
      }
    }
  }

  mutating func add(_ other: LeftOutItems) {
    links += other.links
    devices += other.devices
    unsafeNames += other.unsafeNames
  }
}
