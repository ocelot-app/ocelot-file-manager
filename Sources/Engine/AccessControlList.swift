import Darwin.membership
import Foundation

/// The extended (NFSv4-style) ACL of an item, as plain data: who, allow or
/// deny, which rights, how they inherit. `PermissionService` converts it
/// to and from the kernel's `acl_t`.
public struct ACL: Hashable, Sendable {
  public var entries: [ACLEntry]

  public init(entries: [ACLEntry] = []) { self.entries = entries }

  public static let empty = ACL()
  public var isEmpty: Bool { entries.isEmpty }

  /// The same list for a file: inheritance flags only mean something on folders,
  /// and an inherit-only entry grants nothing to a file.
  public var forFile: ACL {
    ACL(
      entries: entries.filter { !$0.inheritance.contains(.onlyInherit) }.map {
        var entry = $0
        entry.inheritance = []
        return entry
      })
  }
}

/// A user or group, identified the way ACLs do: by UUID. `id` and `name` are
/// resolved for display and may be missing (a deleted account, a foreign disk).
public struct Principal: Hashable, Sendable {
  public enum Kind: Sendable, Hashable { case user, group, unknown }

  public var uuid: UUID
  public var kind: Kind
  public var id: UInt32?
  public var name: String?

  public init(uuid: UUID, kind: Kind, id: UInt32? = nil, name: String? = nil) {
    self.uuid = uuid
    self.kind = kind
    self.id = id
    self.name = name
  }

  /// The name when known, else the UUID — never blank.
  public var displayName: String { name ?? uuid.uuidString }

  public static func user(_ uid: UInt32) -> Principal? {
    var raw = uuid_t(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    guard mbr_uid_to_uuid(uid, &raw) == 0 else { return nil }
    return Principal(uuid: UUID(uuid: raw), kind: .user, id: uid, name: PrincipalNames.user(uid))
  }

  public static func group(_ gid: UInt32) -> Principal? {
    var raw = uuid_t(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    guard mbr_gid_to_uuid(gid, &raw) == 0 else { return nil }
    return Principal(uuid: UUID(uuid: raw), kind: .group, id: gid, name: PrincipalNames.group(gid))
  }

  /// The well-known "everyone" group (gid 12).
  public static var everyone: Principal? { group(12) }

  /// Resolves a UUID read from an ACL entry back to an account.
  public static func resolve(_ uuid: UUID) -> Principal {
    var raw = uuid.uuid
    var id: id_t = 0
    var type: Int32 = 0
    guard mbr_uuid_to_id(&raw, &id, &type) == 0 else {
      return Principal(uuid: uuid, kind: .unknown)
    }
    if type == ID_TYPE_UID {
      return Principal(uuid: uuid, kind: .user, id: id, name: PrincipalNames.user(id))
    }
    if type == ID_TYPE_GID {
      return Principal(uuid: uuid, kind: .group, id: id, name: PrincipalNames.group(id))
    }
    return Principal(uuid: uuid, kind: .unknown, id: id)
  }
}

/// Account names by id, cached: the directory lookup behind `getpwuid_r`
/// can ask a network directory, and a listing asks for the same few ids.
enum PrincipalNames {
  private static let lock = NSLock()
  // Guarded by `lock`. A nil value is a miss, remembered too: an unknown id
  // would otherwise ask the (maybe network) directory on every row.
  private static var users: [UInt32: String?] = [:]
  private static var groups: [UInt32: String?] = [:]
  /// Larger than any real account record; `getpwuid_r` fails with ERANGE instead of overflowing.
  private static let bufferSize = 4_096

  /// The lookup itself runs outside the lock: a slow directory must not hold
  /// every other caller up. Two callers may both look the same id up once.
  static func user(_ uid: UInt32) -> String? {
    if let cached = cachedUser(uid) { return cached }
    var record = passwd()
    var buffer = [CChar](repeating: 0, count: bufferSize)
    var found: UnsafeMutablePointer<passwd>?
    let name: String? =
      getpwuid_r(uid, &record, &buffer, buffer.count, &found) == 0
      ? found.map { String(cString: $0.pointee.pw_name) } : nil
    lock.lock()
    users[uid] = .some(name)
    lock.unlock()
    return name
  }

  /// Read under the lock: a table passed by value would be copied before the
  /// lock is taken, racing a writer on another thread. `.some(nil)` is a
  /// remembered miss, `nil` not looked up yet.
  private static func cachedUser(_ uid: UInt32) -> String?? {
    lock.lock()
    defer { lock.unlock() }
    return users[uid]
  }

  private static func cachedGroup(_ gid: UInt32) -> String?? {
    lock.lock()
    defer { lock.unlock() }
    return groups[gid]
  }

  static func group(_ gid: UInt32) -> String? {
    if let cached = cachedGroup(gid) { return cached }
    var record = Darwin.group()
    var buffer = [CChar](repeating: 0, count: bufferSize)
    var found: UnsafeMutablePointer<group>?
    let name: String? =
      getgrgid_r(gid, &record, &buffer, buffer.count, &found) == 0
      ? found.map { String(cString: $0.pointee.gr_name) } : nil
    lock.lock()
    groups[gid] = .some(name)
    lock.unlock()
    return name
  }
}

/// The fine-grained rights of `sys/acl.h`, with `ls -le` spellings.
public enum ACLRight: String, CaseIterable, Hashable, Sendable {
  case read, write, execute, delete, append
  case deleteChild = "delete_child"
  case readAttributes = "readattr"
  case writeAttributes = "writeattr"
  case readExtendedAttributes = "readextattr"
  case writeExtendedAttributes = "writeextattr"
  case readSecurity = "readsecurity"
  case writeSecurity = "writesecurity"
  case changeOwner = "chown"

  var permission: acl_perm_t {
    switch self {
    case .read: return ACL_READ_DATA
    case .write: return ACL_WRITE_DATA
    case .execute: return ACL_EXECUTE
    case .delete: return ACL_DELETE
    case .append: return ACL_APPEND_DATA
    case .deleteChild: return ACL_DELETE_CHILD
    case .readAttributes: return ACL_READ_ATTRIBUTES
    case .writeAttributes: return ACL_WRITE_ATTRIBUTES
    case .readExtendedAttributes: return ACL_READ_EXTATTRIBUTES
    case .writeExtendedAttributes: return ACL_WRITE_EXTATTRIBUTES
    case .readSecurity: return ACL_READ_SECURITY
    case .writeSecurity: return ACL_WRITE_SECURITY
    case .changeOwner: return ACL_CHANGE_OWNER
    }
  }
}

/// How an entry on a folder reaches what is created inside it.
public struct ACLInheritance: OptionSet, Hashable, Sendable {
  public let rawValue: UInt8
  public init(rawValue: UInt8) { self.rawValue = rawValue }

  public static let fileInherit = ACLInheritance(rawValue: 1 << 0)
  public static let directoryInherit = ACLInheritance(rawValue: 1 << 1)
  public static let limitInherit = ACLInheritance(rawValue: 1 << 2)
  public static let onlyInherit = ACLInheritance(rawValue: 1 << 3)
  /// The entry itself was inherited from a parent folder.
  public static let inherited = ACLInheritance(rawValue: 1 << 4)

  static let all: [(ACLInheritance, acl_flag_t, String)] = [
    (.fileInherit, ACL_ENTRY_FILE_INHERIT, "file_inherit"),
    (.directoryInherit, ACL_ENTRY_DIRECTORY_INHERIT, "directory_inherit"),
    (.limitInherit, ACL_ENTRY_LIMIT_INHERIT, "limit_inherit"),
    (.onlyInherit, ACL_ENTRY_ONLY_INHERIT, "only_inherit"),
    (.inherited, ACL_ENTRY_INHERITED, "inherited"),
  ]
}

public struct ACLEntry: Hashable, Sendable {
  public var principal: Principal
  public var allow: Bool
  public var rights: Set<ACLRight>
  public var inheritance: ACLInheritance

  public init(
    principal: Principal, allow: Bool = true, rights: Set<ACLRight>,
    inheritance: ACLInheritance = []
  ) {
    self.principal = principal
    self.allow = allow
    self.rights = rights
    self.inheritance = inheritance
  }

  /// "user:alice allow read,write,file_inherit" — the `ls -le` line.
  public var description: String {
    let who: String
    switch principal.kind {
    case .user: who = "user:\(principal.displayName)"
    case .group: who = "group:\(principal.displayName)"
    case .unknown: who = principal.displayName
    }
    let rightNames = ACLRight.allCases.filter { rights.contains($0) }.map(\.rawValue)
    let flagNames = ACLInheritance.all.filter { inheritance.contains($0.0) }.map(\.2)
    return "\(who) \(allow ? "allow" : "deny") \((rightNames + flagNames).joined(separator: ","))"
  }
}
