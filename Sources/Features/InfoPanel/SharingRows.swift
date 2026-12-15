import Foundation

/// One line of the Sharing & Permissions table: the owner, the group
/// and everyone come from the Unix bits, then one line per ACL entry.
struct SharingRow: Identifiable, Equatable {
  enum Subject: Equatable {
    case posix(PermissionClass)
    /// Index into the (draft) ACL's entries.
    case acl(Int)
  }

  let subject: Subject
  let name: String
  let isGroup: Bool
  /// nil → the bits or rights fit no level ("Custom"), or items disagree ("Mixed").
  let level: AccessLevel?
  /// What the menu says when `level` is nil.
  var unknownTitle = String(localized: "Custom")
  var id: String {
    switch subject {
    case .posix(let whose): return "posix-\(whose)"
    case .acl(let index): return "acl-\(index)"
    }
  }
  var isACL: Bool { if case .acl = subject { return true } else { return false } }

  static let me = String(localized: "(Me)")

  /// Rows for what the items WILL be (the draft applied). ACL rows only for a
  /// single item: entries of different items do not line up.
  @MainActor
  static func rows(for permissions: [FilePermissions], draft: PermissionsDraft) -> [SharingRow] {
    guard let first = permissions.first else { return [] }
    let previews = permissions.map { (item: $0, snapshot: draft.preview($0)) }
    func level(_ whose: PermissionClass) -> AccessLevel? {
      let levels = Set(
        previews.map {
          AccessLevel.level(of: $0.snapshot.mode, for: whose, isDirectory: $0.item.isDirectory)
        })
      // items disagree: "Mixed"
      guard levels.count == 1, let only = levels.first else { return nil }
      return only
    }
    var rows = [
      SharingRow(
        subject: .posix(.owner), name: ownerName(permissions), isGroup: false, level: level(.owner)),
      SharingRow(
        subject: .posix(.group), name: groupName(permissions), isGroup: true, level: level(.group)),
      SharingRow(
        subject: .posix(.others), name: String(localized: "everyone"), isGroup: true,
        level: level(.others)),
    ]
    guard permissions.count == 1 else {
      return rows.map { row in
        var row = row
        row.unknownTitle = String(localized: "Mixed")
        return row
      }
    }
    for (index, entry) in draft.preview(first).acl.entries.enumerated() {
      rows.append(
        SharingRow(
          subject: .acl(index), name: entry.principal.displayName,
          isGroup: entry.principal.kind == .group, level: AccessLevel.level(of: entry)))
    }
    return rows
  }

  private static func ownerName(_ permissions: [FilePermissions]) -> String {
    guard let first = permissions.first, permissions.allSatisfy({ $0.ownerID == first.ownerID })
    else {
      return String(localized: "Mixed")
    }
    return first.isOwnedByCurrentUser ? "\(first.ownerName) \(me)" : first.ownerName
  }

  private static func groupName(_ permissions: [FilePermissions]) -> String {
    guard let first = permissions.first, permissions.allSatisfy({ $0.groupID == first.groupID })
    else {
      return String(localized: "Mixed")
    }
    return first.groupName
  }

  /// Rows whose name or level differ from what is on disk (shown in the
  /// accent colour until Apply). A new ACL entry has no row on disk at all.
  @MainActor
  static func pendingIDs(for permissions: [FilePermissions], draft: PermissionsDraft) -> Set<String>
  {
    let onDisk = Dictionary(
      rows(for: permissions, draft: PermissionsDraft()).map { ($0.id, $0) },
      uniquingKeysWith: { first, _ in first })
    return Set(rows(for: permissions, draft: draft).filter { onDisk[$0.id] != $0 }.map(\.id))
  }

  /// The line above the table: what this user may do with the item(s).
  static func accessSummary(_ permissions: [FilePermissions]) -> String? {
    guard let access = permissions.first?.access, permissions.allSatisfy({ $0.access == access })
    else { return nil }
    switch (access.canRead, access.canWrite) {
    case (true, true): return String(localized: "You can read and write")
    case (true, false): return String(localized: "You can only read")
    case (false, true): return String(localized: "You can only write (Drop Box)")
    case (false, false): return String(localized: "You have no access")
    }
  }
}
