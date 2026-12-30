import Foundation

/// One of three: off, on, or different across the selected items.
public enum TriState: Sendable, Equatable {
  case off, on, mixed

  init(_ values: [Bool]) {
    guard let first = values.first else {
      self = .off
      return
    }
    self = values.allSatisfy { $0 == first } ? (first ? .on : .off) : .mixed
  }

  public var isOn: Bool { self == .on }
}

/// What the Info panel shows for one or several items: each bit and flag as
/// a tri-state, names only when every item agrees, editing only when every
/// item may be changed by this user.
public struct PermissionsSummary: Equatable, Sendable {
  public let count: Int
  /// nil when the items have different owners (shown as "Mixed").
  public let ownerName: String?
  public let groupName: String?
  /// "755" when every item has the same mode, nil otherwise.
  public let octal: String?
  /// "rwxr-xr-x (755)" when every item has the same mode, nil otherwise.
  public let modeDescription: String?
  public let canChange: Bool
  public let isOnReadOnlyDisk: Bool
  public let containsDirectory: Bool
  public let volumeSupportsACL: Bool
  private let bits: [PermissionClass: [PermissionBit: TriState]]
  private let flags: [UInt32: TriState]
  public let hidesExtension: TriState

  public init(_ permissions: [FilePermissions]) {
    count = permissions.count
    let owners = Set(permissions.map(\.ownerID))
    ownerName = owners.count == 1 ? permissions.first?.ownerName : nil
    let groups = Set(permissions.map(\.groupID))
    groupName = groups.count == 1 ? permissions.first?.groupName : nil
    let modes = Set(permissions.map(\.mode))
    octal = modes.count == 1 ? permissions.first?.mode.octal : nil
    modeDescription = modes.count == 1 ? permissions.first?.mode.described : nil
    isOnReadOnlyDisk = permissions.contains(where: \.isOnReadOnlyDisk)
    canChange = !permissions.isEmpty && permissions.allSatisfy(\.canChange)
    containsDirectory = permissions.contains(where: \.isDirectory)
    volumeSupportsACL = !permissions.isEmpty && permissions.allSatisfy(\.volumeSupportsACL)
    var bits: [PermissionClass: [PermissionBit: TriState]] = [:]
    for whose in PermissionClass.allCases {
      bits[whose] = Dictionary(
        uniqueKeysWithValues: PermissionBit.allCases.map { bit in
          (bit, TriState(permissions.map { $0.mode.has(bit, for: whose) }))
        })
    }
    self.bits = bits
    flags = Dictionary(
      uniqueKeysWithValues: FileFlags.userEditableInOrder.map { flag in
        (flag.rawValue, TriState(permissions.map { $0.flags.contains(flag) }))
      })
    hidesExtension = TriState(permissions.map(\.snapshot.hidesExtension))
  }

  public func bit(_ bit: PermissionBit, for whose: PermissionClass) -> TriState {
    bits[whose]?[bit] ?? .off
  }

  public func flag(_ flag: FileFlags) -> TriState {
    flags[flag.rawValue] ?? .off
  }
}
