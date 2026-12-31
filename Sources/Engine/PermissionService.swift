import Foundation

public enum PermissionError: Error, Equatable, LocalizedError {
  /// The caller is neither the owner nor root.
  case notPermitted(URL)
  case failed(URL, String)

  public var errorDescription: String? {
    switch self {
    case .notPermitted: return String(localized: "Only the owner can change permissions.")
    case .failed(_, let reason): return reason
    }
  }
}

/// Reads and writes permissions, flags and ACLs. Every call is a
/// blocking syscall sequence: callers run it off the main actor. Nothing here
/// follows a symbolic link — `lstat`, `lchmod`, `lchflags`, `acl_*_link_np`.
public struct PermissionService: Sendable {
  public init() {}

  // MARK: Reading

  public func read(_ url: URL) throws -> FilePermissions {
    let path = url.path
    var info = stat()
    guard lstat(path, &info) == 0 else { throw Self.error(for: url) }
    let isLink = (info.st_mode & S_IFMT) == S_IFLNK
    let euid = geteuid()
    // A URL caches resource values for its lifetime: the same URL read after a
    // change would still answer with the old bits.
    var fresh = url
    fresh.removeAllCachedResourceValues()
    let hidesExtension =
      isLink
      ? false
      : ((try? fresh.resourceValues(forKeys: [.hasHiddenExtensionKey]))?.hasHiddenExtension ?? false)
    let supportsACL =
      (try? fresh.resourceValues(forKeys: [.volumeSupportsExtendedSecurityKey]))?
      .volumeSupportsExtendedSecurity ?? false
    let snapshot = PermissionSnapshot(
      mode: POSIXMode(rawValue: UInt16(info.st_mode & 0o7777)),
      flags: FileFlags(rawValue: info.st_flags),
      hidesExtension: hidesExtension,
      acl: isLink ? .empty : readACL(path))
    let isOnReadOnlyDisk = Self.isOnReadOnlyDisk(path)
    var permissions = FilePermissions(
      url: url, isDirectory: (info.st_mode & S_IFMT) == S_IFDIR, isSymbolicLink: isLink,
      ownerID: info.st_uid, ownerName: PrincipalNames.user(info.st_uid) ?? String(info.st_uid),
      groupID: info.st_gid, groupName: PrincipalNames.group(info.st_gid) ?? String(info.st_gid),
      snapshot: snapshot, canChange: !isOnReadOnlyDisk && (euid == 0 || euid == info.st_uid),
      volumeSupportsACL: supportsACL, access: Self.access(path, isLink: isLink))
    permissions.isOnReadOnlyDisk = isOnReadOnlyDisk
    return permissions
  }

  private static func isOnReadOnlyDisk(_ path: String) -> Bool {
    var volume = statfs()
    return statfs(path, &volume) == 0 && volume.f_flags & UInt32(MNT_RDONLY) != 0
  }

  /// Asks the kernel, so ACL entries and group membership count. `access(2)`
  /// follows links; a link's own access means nothing, so it reads as none.
  private static func access(_ path: String, isLink: Bool) -> UserAccess {
    guard !isLink else { return UserAccess(canRead: false, canWrite: false) }
    return UserAccess(
      canRead: Darwin.access(path, R_OK) == 0, canWrite: Darwin.access(path, W_OK) == 0)
  }

  /// Locked (`uchg`) items among `urls`: these refuse rename, move and
  /// deletion. An item of a server or an archive has a path too, and what
  /// lies at that path on this Mac is another file.
  public static func lockedItems(among urls: [URL]) -> [URL] {
    urls.filter { url in
      guard url.isFileURL else { return false }
      var info = stat()
      return lstat(url.path, &info) == 0 && FileFlags(rawValue: info.st_flags).contains(.locked)
    }
  }

  // MARK: Writing

  /// Applies `change` on top of the item's current state; returns the undo record.
  public func apply(_ change: PermissionChange, to url: URL) throws -> PermissionRecord {
    let current = try read(url)
    guard current.canChange else { throw PermissionError.notPermitted(url) }
    let wanted = change.applied(to: current.snapshot)
    try write(wanted, over: current.snapshot, at: url)
    return PermissionRecord(url: url, before: current.snapshot, after: try read(url).snapshot)
  }

  /// Undo: puts `snapshot` back, touching only what differs from the current state.
  public func restore(_ snapshot: PermissionSnapshot, at url: URL) throws {
    let current = try read(url)
    try write(snapshot, over: current.snapshot, at: url)
  }

  /// Flags go last: once an item is locked nothing else about it can be
  /// changed, and unlocking has to come first for the same reason.
  private func write(_ wanted: PermissionSnapshot, over current: PermissionSnapshot, at url: URL)
    throws
  {
    let path = url.path
    if current.flags.contains(.locked), !wanted.flags.contains(.locked) {
      try check(lchflags(path, wanted.flags.rawValue), url)
    }
    if wanted.mode != current.mode { try check(lchmod(path, mode_t(wanted.mode.rawValue)), url) }
    if wanted.acl != current.acl { try writeACL(wanted.acl, path: path, url: url) }
    if wanted.hidesExtension != current.hidesExtension {
      do {
        try (url as NSURL).setResourceValue(
          NSNumber(value: wanted.hidesExtension), forKey: .hasHiddenExtensionKey)
      } catch {
        throw PermissionError.failed(url, (error as NSError).localizedDescription)
      }
    }
    if wanted.flags != current.flags { try check(lchflags(path, wanted.flags.rawValue), url) }
  }

  private func check(_ status: Int32, _ url: URL) throws {
    guard status != 0 else { return }
    throw Self.error(for: url)
  }

  private static func error(for url: URL) -> PermissionError {
    let code = errno
    if code == EPERM || code == EACCES { return .notPermitted(url) }
    return .failed(url, String(cString: strerror(code)))
  }

  // MARK: Enclosed items

  public struct EnclosedOutcome: Sendable {
    public var records: [PermissionRecord] = []
    public var failures: [Rejection] = []
    public var cancelled = false
  }

  /// Everything inside `folder` (packages are entered, links are counted but
  /// never followed), for the confirmation and the progress total.
  public func enclosedItemCount(of folder: URL) -> Int {
    var count = 0
    guard
      let enumerator = FileManager.default.enumerator(
        at: folder, includingPropertiesForKeys: [], options: [])
    else { return 0 }
    for case _ as URL in enumerator {
      count += 1
      if count.isMultiple(of: Cooperative.cancellationStride), Task.isCancelled { break }
    }
    return count
  }

  /// "Apply to enclosed items": `folders` go on every enclosed
  /// folder, `files` on every file; symbolic links are left alone (their own
  /// bits mean nothing and following them could reach anywhere). A child that
  /// cannot be read or changed is reported, not fatal. Cancellation keeps
  /// what was done so far (the records undo it).
  public func applyToEnclosed(
    folders folderChange: PermissionChange, files fileChange: PermissionChange, in folder: URL,
    progress: @Sendable (Int, String) -> Void
  ) -> EnclosedOutcome {
    var outcome = EnclosedOutcome()
    var done = 0
    let enumerator = FileManager.default.enumerator(
      at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey], options: []
    ) { url, error in
      outcome.failures.append(Rejection(source: url, reason: error.localizedDescription))
      return true
    }
    guard let enumerator else { return outcome }
    for case let child as URL in enumerator {
      if Task.isCancelled {
        outcome.cancelled = true
        break
      }
      done += 1
      progress(done, child.lastPathComponent)
      let values = try? child.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
      if values?.isSymbolicLink == true { continue }
      let change = values?.isDirectory == true ? folderChange : fileChange
      do {
        outcome.records.append(try apply(change, to: child))
      } catch {
        outcome.failures.append(Rejection(source: child, reason: error.localizedDescription))
      }
    }
    return outcome
  }

  // MARK: ACL ↔ acl_t

  /// No ACL (ENOENT) and an unreadable one both read as empty: the Info panel
  /// shows the POSIX bits either way.
  func readACL(_ path: String) -> ACL {
    guard let raw = acl_get_link_np(path, ACL_TYPE_EXTENDED) else { return .empty }
    defer { acl_free(UnsafeMutableRawPointer(raw)) }
    var entries: [ACLEntry] = []
    var entry: acl_entry_t?
    var status = acl_get_entry(raw, ACL_FIRST_ENTRY.rawValue, &entry)
    while status == 0, let current = entry {
      if let parsed = Self.parse(current) { entries.append(parsed) }
      status = acl_get_entry(raw, ACL_NEXT_ENTRY.rawValue, &entry)
    }
    return ACL(entries: entries)
  }

  private static func parse(_ entry: acl_entry_t) -> ACLEntry? {
    var tag = ACL_UNDEFINED_TAG
    guard acl_get_tag_type(entry, &tag) == 0, tag == ACL_EXTENDED_ALLOW || tag == ACL_EXTENDED_DENY,
      let qualifier = acl_get_qualifier(entry)
    else { return nil }
    let uuid = UUID(uuid: qualifier.assumingMemoryBound(to: uuid_t.self).pointee)
    acl_free(qualifier)
    var permissions: acl_permset_t?
    var flags: acl_flagset_t?
    guard acl_get_permset(entry, &permissions) == 0, let permissions,
      acl_get_flagset_np(UnsafeMutableRawPointer(entry), &flags) == 0, let flags
    else { return nil }
    let rights = Set(ACLRight.allCases.filter { acl_get_perm_np(permissions, $0.permission) == 1 })
    var inheritance = ACLInheritance()
    for (flag, raw, _) in ACLInheritance.all where acl_get_flag_np(flags, raw) == 1 {
      inheritance.insert(flag)
    }
    return ACLEntry(
      principal: Principal.resolve(uuid), allow: tag == ACL_EXTENDED_ALLOW, rights: rights,
      inheritance: inheritance)
  }

  private func writeACL(_ acl: ACL, path: String, url: URL) throws {
    // `acl_create_entry` may reallocate the list, hence the optional variable it grows in place.
    var raw: acl_t? = acl_init(Int32(max(1, acl.entries.count)))
    defer { if let raw { acl_free(UnsafeMutableRawPointer(raw)) } }
    for entry in acl.entries { try Self.append(entry, to: &raw, url: url) }
    guard let built = raw else { throw Self.aclFailure(url, step: "acl_init") }
    try check(acl_set_link_np(path, ACL_TYPE_EXTENDED, built), url)
  }

  /// The user reads what went wrong; the failing call and errno go to the log.
  static func aclFailure(_ url: URL, step: String) -> PermissionError {
    NSLog("PermissionService: %@ failed for %@: %d", step, url.path, errno)
    return .failed(
      url,
      String(
        localized:
          "The access list of “\(NameDirection.isolated(url.lastPathComponent))” could not be built."
      ))
  }

  private static func append(_ entry: ACLEntry, to acl: inout acl_t?, url: URL) throws {
    var created: acl_entry_t?
    guard acl_create_entry(&acl, &created) == 0, let created else {
      throw aclFailure(url, step: "acl_create_entry")
    }
    guard acl_set_tag_type(created, entry.allow ? ACL_EXTENDED_ALLOW : ACL_EXTENDED_DENY) == 0
    else {
      throw aclFailure(url, step: "acl_set_tag_type")
    }
    var uuid = entry.principal.uuid.uuid
    let qualified = withUnsafePointer(to: &uuid) {
      acl_set_qualifier(created, UnsafeRawPointer($0))
    }
    guard qualified == 0 else { throw aclFailure(url, step: "acl_set_qualifier") }
    var permissions: acl_permset_t?
    guard acl_get_permset(created, &permissions) == 0, let permissions else {
      throw aclFailure(url, step: "acl_get_permset")
    }
    for right in ACLRight.allCases where entry.rights.contains(right) {
      acl_add_perm(permissions, right.permission)
    }
    var flags: acl_flagset_t?
    guard acl_get_flagset_np(UnsafeMutableRawPointer(created), &flags) == 0, let flags else {
      throw aclFailure(url, step: "acl_get_flagset_np")
    }
    for (flag, raw, _) in ACLInheritance.all where entry.inheritance.contains(flag) {
      acl_add_flag_np(flags, raw)
    }
  }
}
