import Foundation

/// The four access levels of a row in the Sharing & Permissions table
/// (Read & Write, Read only, Write only, No Access), and how they map onto
/// POSIX bits and ACL rights.
enum AccessLevel: CaseIterable, Identifiable {
  case readWrite, readOnly, writeOnly, noAccess

  var id: Self { self }

  var title: String {
    switch self {
    case .readWrite: return String(localized: "Read & Write")
    case .readOnly: return String(localized: "Read only")
    case .writeOnly: return String(localized: "Write only (Drop Box)")
    case .noAccess: return String(localized: "No Access")
    }
  }

  // MARK: POSIX

  /// The bits of one class. A folder needs search (x) to be read or written
  /// into, so x follows the level there; a file keeps its own execute bit.
  func modeChange(for whose: PermissionClass, isDirectory: Bool) -> PermissionChange {
    let read = POSIXMode.bit(.read, for: whose)
    let write = POSIXMode.bit(.write, for: whose)
    let search = isDirectory ? POSIXMode.bit(.execute, for: whose) : 0
    var change = PermissionChange()
    switch self {
    case .readWrite:
      change.modeSet = read | write | search
    case .readOnly:
      change.modeSet = read | search
      change.modeClear = write
    case .writeOnly:
      change.modeSet = write | search
      change.modeClear = read
    case .noAccess:
      change.modeClear = read | write | search
    }
    return change
  }

  /// The level a class has now; nil when the bits fit no word ("Custom").
  static func level(of mode: POSIXMode, for whose: PermissionClass, isDirectory: Bool)
    -> AccessLevel?
  {
    let read = mode.has(.read, for: whose)
    let write = mode.has(.write, for: whose)
    let search = mode.has(.execute, for: whose)
    // r without x cannot be listed: custom
    if isDirectory, !search { return read || write ? nil : .noAccess }
    switch (read, write) {
    case (true, true): return .readWrite
    case (true, false): return .readOnly
    case (false, true): return .writeOnly
    case (false, false): return .noAccess
    }
  }

  // MARK: ACL

  /// The rights an ACL entry gets for "Read only" / "Read & Write": the set
  /// the system's own permission editor writes, so entries made here and
  /// there read the same.
  static let readRights: Set<ACLRight> = [
    .read, .execute, .readAttributes, .readExtendedAttributes, .readSecurity,
  ]
  static let writeRights: Set<ACLRight> = [
    .write, .append, .delete, .deleteChild, .writeAttributes, .writeExtendedAttributes,
  ]

  /// nil for No Access: the entry is removed instead (an allow entry that
  /// grants nothing is meaningless).
  var rights: Set<ACLRight>? {
    switch self {
    case .readWrite: return Self.readRights.union(Self.writeRights)
    case .readOnly: return Self.readRights
    case .writeOnly: return Self.writeRights
    case .noAccess: return nil
    }
  }

  /// The level an entry shows; nil ("Custom") for deny entries and rights
  /// that fit no word — those stay editable only by removing the entry.
  static func level(of entry: ACLEntry) -> AccessLevel? {
    guard entry.allow else { return nil }
    let reads = entry.rights.isSuperset(of: readRights)
    let writes = entry.rights.isSuperset(of: writeRights)
    switch (reads, writes) {
    case (true, true): return .readWrite
    case (true, false): return entry.rights.isSubset(of: readRights) ? .readOnly : nil
    case (false, true): return entry.rights.isSubset(of: writeRights) ? .writeOnly : nil
    case (false, false): return nil
    }
  }

  /// New entries on a folder reach what is created inside it (the usual
  /// default for folder entries).
  static func inheritance(isDirectory: Bool) -> ACLInheritance {
    isDirectory ? [.fileInherit, .directoryInherit] : []
  }
}
