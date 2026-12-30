import Foundation

/// POSIX permissions, BSD file flags and the Finder "hide extension" bit of
/// one item, as plain data. `PermissionService` reads and writes
/// them; the Info panel edits them; `FileOp.permissions` undoes them.

/// Whose bits: the owner's, the group's, everyone else's.
public enum PermissionClass: CaseIterable, Sendable, Hashable {
  case owner, group, others

  /// Position of the class's rwx triplet inside the mode word.
  var shift: UInt16 {
    switch self {
    case .owner: return 6
    case .group: return 3
    case .others: return 0
    }
  }
}

public enum PermissionBit: CaseIterable, Sendable, Hashable {
  case read, write, execute

  var value: UInt16 {
    switch self {
    case .read: return 4
    case .write: return 2
    case .execute: return 1
    }
  }
}

/// The low 12 bits of `st_mode`: rwx for three classes plus setuid, setgid and sticky.
public struct POSIXMode: Hashable, Sendable {
  public var rawValue: UInt16

  public static let permissionMask: UInt16 = 0o777
  public static let specialMask: UInt16 = 0o7000
  public static let setUserID: UInt16 = 0o4000
  public static let setGroupID: UInt16 = 0o2000
  public static let sticky: UInt16 = 0o1000

  public init(rawValue: UInt16) {
    self.rawValue = rawValue & (Self.permissionMask | Self.specialMask)
  }

  public static func bit(_ bit: PermissionBit, for whose: PermissionClass) -> UInt16 {
    bit.value << whose.shift
  }

  public func has(_ bit: PermissionBit, for whose: PermissionClass) -> Bool {
    rawValue & Self.bit(bit, for: whose) != 0
  }

  public func setting(_ bit: PermissionBit, for whose: PermissionClass, to on: Bool) -> POSIXMode {
    let mask = Self.bit(bit, for: whose)
    return POSIXMode(rawValue: on ? rawValue | mask : rawValue & ~mask)
  }

  public var hasSetUserID: Bool { rawValue & Self.setUserID != 0 }
  public var hasSetGroupID: Bool { rawValue & Self.setGroupID != 0 }
  public var isSticky: Bool { rawValue & Self.sticky != 0 }
  public var hasSpecialBits: Bool { rawValue & Self.specialMask != 0 }

  /// "755", or four digits ("4755") when a special bit is set.
  public var octal: String {
    let digits = String(
      rawValue & (hasSpecialBits ? Self.specialMask | Self.permissionMask : Self.permissionMask),
      radix: 8)
    return String(repeating: "0", count: max(0, 3 - digits.count)) + digits
  }

  /// "rwxr-xr-x", the `ls -l` spelling: setuid and setgid show as s/S in the
  /// owner's and the group's execute place, sticky as t/T in everyone's
  /// (lower case when the execute bit is set too).
  public var symbolic: String {
    var text = ""
    for whose in PermissionClass.allCases {
      text += has(.read, for: whose) ? "r" : "-"
      text += has(.write, for: whose) ? "w" : "-"
      text += executePlace(for: whose)
    }
    return text
  }

  private func executePlace(for whose: PermissionClass) -> String {
    let executes = has(.execute, for: whose)
    let special: Bool
    switch whose {
    case .owner: special = hasSetUserID
    case .group: special = hasSetGroupID
    case .others: special = isSticky
    }
    guard special else { return executes ? "x" : "-" }
    let letter = whose == .others ? "t" : "s"
    return executes ? letter : letter.uppercased()
  }

  /// "rw-r--r-- (644)": letters first, the number for those who think in it.
  public var described: String { "\(symbolic) (\(octal))" }
}

/// BSD `st_flags`, the ones the app names: the two the owner may change, and
/// the mark of a placeholder whose contents are not on the disk. Any other
/// bit of an item is kept as it is.
public struct FileFlags: OptionSet, Hashable, Sendable {
  public let rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }

  public static let hidden = FileFlags(rawValue: UInt32(UF_HIDDEN))
  public static let locked = FileFlags(rawValue: UInt32(UF_IMMUTABLE))
  public static let dataless = FileFlags(rawValue: UInt32(SF_DATALESS))

  /// What the owner may toggle from the Info panel.
  public static let userEditableInOrder: [FileFlags] = [.hidden, .locked]
}

/// Everything about one item that permissions editing can change, captured
/// before and after a change so Undo restores it exactly.
public struct PermissionSnapshot: Hashable, Sendable {
  public var mode: POSIXMode
  public var flags: FileFlags
  public var hidesExtension: Bool
  public var acl: ACL

  public init(mode: POSIXMode, flags: FileFlags, hidesExtension: Bool, acl: ACL = .empty) {
    self.mode = mode
    self.flags = flags
    self.hidesExtension = hidesExtension
    self.acl = acl
  }
}

public struct FilePermissions: Equatable, Sendable {
  public var url: URL
  public var isDirectory: Bool
  public var isSymbolicLink: Bool
  public var ownerID: UInt32
  public var ownerName: String
  public var groupID: UInt32
  public var groupName: String
  public var snapshot: PermissionSnapshot
  /// Only the owner (or root) may change mode, flags and ACL.
  public var canChange: Bool
  /// Nobody can change anything on this disk, its owner included.
  public var isOnReadOnlyDisk = false
  /// False on volumes without ACL support (FAT, some network shares): no Sharing & Permissions table.
  public var volumeSupportsACL: Bool
  /// What this user may actually do, as the kernel decides it (mode, ACL,
  /// group membership): the "You can only read" line of Properties.
  public var access: UserAccess

  public init(
    url: URL, isDirectory: Bool, isSymbolicLink: Bool = false, ownerID: UInt32, ownerName: String,
    groupID: UInt32, groupName: String, snapshot: PermissionSnapshot, canChange: Bool,
    volumeSupportsACL: Bool = true, access: UserAccess = UserAccess(canRead: true, canWrite: true)
  ) {
    self.url = url
    self.isDirectory = isDirectory
    self.isSymbolicLink = isSymbolicLink
    self.ownerID = ownerID
    self.ownerName = ownerName
    self.groupID = groupID
    self.groupName = groupName
    self.snapshot = snapshot
    self.canChange = canChange
    self.volumeSupportsACL = volumeSupportsACL
    self.access = access
  }

  /// The owner class is the one that decides this user's access (POSIX checks it first).
  public var isOwnedByCurrentUser: Bool { ownerID == geteuid() }
  public var mode: POSIXMode { snapshot.mode }
  public var flags: FileFlags { snapshot.flags }
  public var isLocked: Bool { snapshot.flags.contains(.locked) }
}

public struct UserAccess: Hashable, Sendable {
  public var canRead: Bool
  public var canWrite: Bool

  public init(canRead: Bool, canWrite: Bool) {
    self.canRead = canRead
    self.canWrite = canWrite
  }
}

/// A partial edit: bits to set and clear, flags to set and clear, an optional
/// new extension-hiding bit and an optional replacement ACL. Applied on top
/// of whatever the item has at write time, so two edits never fight.
public struct PermissionChange: Equatable, Sendable {
  public var modeSet: UInt16 = 0
  public var modeClear: UInt16 = 0
  public var flagsSet: FileFlags = []
  public var flagsClear: FileFlags = []
  public var hidesExtension: Bool?
  public var acl: ACL?

  public init() {}

  public static func mode(_ bit: PermissionBit, for whose: PermissionClass, on: Bool)
    -> PermissionChange
  {
    var change = PermissionChange()
    if on {
      change.modeSet = POSIXMode.bit(bit, for: whose)
    } else {
      change.modeClear = POSIXMode.bit(bit, for: whose)
    }
    return change
  }

  public static func flag(_ flag: FileFlags, on: Bool) -> PermissionChange {
    var change = PermissionChange()
    if on { change.flagsSet = flag } else { change.flagsClear = flag }
    return change
  }

  public static func hideExtension(_ on: Bool) -> PermissionChange {
    var change = PermissionChange()
    change.hidesExtension = on
    return change
  }

  public static func acl(_ acl: ACL) -> PermissionChange {
    var change = PermissionChange()
    change.acl = acl
    return change
  }

  public var isEmpty: Bool {
    modeSet == 0 && modeClear == 0 && flagsSet.isEmpty && flagsClear.isEmpty
      && hidesExtension == nil && acl == nil
  }

  public func applied(to snapshot: PermissionSnapshot) -> PermissionSnapshot {
    var result = snapshot
    result.mode = POSIXMode(rawValue: (snapshot.mode.rawValue & ~modeClear) | modeSet)
    result.flags = snapshot.flags.subtracting(flagsClear).union(flagsSet)
    if let hidesExtension { result.hidesExtension = hidesExtension }
    if let acl { result.acl = acl }
    return result
  }
}

/// One item's permissions before and after a change (the undo record).
public struct PermissionRecord: Hashable, Sendable {
  public let url: URL
  public let before: PermissionSnapshot
  public let after: PermissionSnapshot

  public init(url: URL, before: PermissionSnapshot, after: PermissionSnapshot) {
    self.url = url
    self.before = before
    self.after = after
  }
}
