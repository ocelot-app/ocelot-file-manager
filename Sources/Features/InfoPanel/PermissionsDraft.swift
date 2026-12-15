import Foundation
import Observation

/// Changes made in Properties that are not on disk yet: privilege levels,
/// flags, the extension bit and (Pro) the ACL. Nothing is written until the
/// user presses Apply and confirms; Reset forgets the draft. Levels are kept
/// per class, not as bits, because a level means different bits for a file
/// and a folder (a folder needs search to be read).
@MainActor
@Observable
final class PermissionsDraft {
  private(set) var levels: [PermissionClass: AccessLevel] = [:]
  private(set) var flags: [UInt32: Bool] = [:]
  private(set) var hidesExtension: Bool?
  /// The whole new list (single item only); nil keeps the item's own.
  var acl: ACL?
  /// Why the last edit was refused ("you would lock yourself out"), shown under the table.
  private(set) var refusal: String?

  func reset() {
    levels = [:]
    flags = [:]
    hidesExtension = nil
    acl = nil
    refusal = nil
  }

  // MARK: Edits

  /// Refused when it would take this user's own read access away (fool-proofing).
  func setLevel(_ level: AccessLevel, for whose: PermissionClass, of permissions: [FilePermissions])
  {
    if let issue = Self.lockOutIssue(level, for: whose, of: permissions) {
      refusal = issue
      return
    }
    refusal = nil
    levels[whose] = level
  }

  func setFlag(_ flag: FileFlags, on: Bool) {
    flags[flag.rawValue] = on
  }

  func setHidesExtension(_ on: Bool) {
    hidesExtension = on
  }

  // MARK: Reading

  /// What `permissions` will be after Apply.
  func preview(_ permissions: FilePermissions) -> PermissionSnapshot {
    change(for: permissions).applied(to: permissions.snapshot)
  }

  /// Only real differences count: choosing the level an item already has is no change.
  func hasChanges(for permissions: [FilePermissions]) -> Bool {
    permissions.contains { preview($0) != $0.snapshot }
  }

  /// The edit for one item, in the Engine's terms.
  func change(for permissions: FilePermissions) -> PermissionChange {
    var change = PermissionChange()
    for (whose, level) in levels {
      let part = level.modeChange(for: whose, isDirectory: permissions.isDirectory)
      change.modeSet |= part.modeSet
      change.modeClear |= part.modeClear
    }
    for (raw, on) in flags {
      if on {
        change.flagsSet.insert(FileFlags(rawValue: raw))
      } else {
        change.flagsClear.insert(FileFlags(rawValue: raw))
      }
    }
    change.hidesExtension = hidesExtension
    change.acl = acl
    return change
  }

  /// Checked again at Apply time: the item may have changed owner meanwhile.
  func validationIssue(for permissions: [FilePermissions]) -> String? {
    for (whose, level) in levels {
      if let issue = Self.lockOutIssue(level, for: whose, of: permissions) { return issue }
    }
    return nil
  }

  /// POSIX decides by the owner class first: if this user owns an item, its
  /// owner row alone says whether they can still read it (and enter a folder).
  /// Write only and No Access on that row would lock them out.
  static func lockOutIssue(
    _ level: AccessLevel, for whose: PermissionClass, of permissions: [FilePermissions]
  ) -> String? {
    guard whose == .owner, level == .writeOnly || level == .noAccess,
      permissions.contains(where: \.isOwnedByCurrentUser)
    else { return nil }
    return String(
      localized: "You can’t take away your own read access: you would lock yourself out.")
  }
}

// MARK: - What is pending

extension PermissionsDraft {
  /// One line per edit that would change something, in the panel's order:
  /// the "N changes" count and the Apply confirmation list. An edit that
  /// matches what the items already have is not a change.
  func changeLines(for permissions: [FilePermissions]) -> [String] {
    var lines: [String] = []
    for (whose, name) in [
      (PermissionClass.owner, String(localized: "Owner")),
      (.group, String(localized: "Group")), (.others, String(localized: "Everyone")),
    ] {
      if let level = levels[whose], changesBits(of: whose, in: permissions) {
        lines.append("\(name): \(level.title)")
      }
    }
    for (flag, name) in [
      (FileFlags.hidden, String(localized: "Hidden")), (.locked, String(localized: "Locked")),
    ] {
      if let on = flags[flag.rawValue], isFlagPending(flag, in: permissions) {
        lines.append("\(name): \(Self.onOff(on))")
      }
    }
    if let hidesExtension, isHideExtensionPending(in: permissions) {
      lines.append(String(localized: "Hide extension: \(Self.onOff(hidesExtension))"))
    }
    if let acl, let original = permissions.first?.snapshot.acl, acl != original {
      lines.append(
        String(localized: "Access list: \(original.entries.count) → \(acl.entries.count) entries"))
    }
    return lines
  }

  /// The flag's checkbox would end up different on some item.
  func isFlagPending(_ flag: FileFlags, in permissions: [FilePermissions]) -> Bool {
    permissions.contains { preview($0).flags.contains(flag) != $0.flags.contains(flag) }
  }

  func isHideExtensionPending(in permissions: [FilePermissions]) -> Bool {
    permissions.contains { preview($0).hidesExtension != $0.snapshot.hidesExtension }
  }

  /// The mode would change on some item (the Mode line turns accent).
  func isModePending(in permissions: [FilePermissions]) -> Bool {
    permissions.contains { preview($0).mode != $0.mode }
  }

  private func changesBits(of whose: PermissionClass, in permissions: [FilePermissions]) -> Bool {
    let mask = POSIXMode.permissionMask & (0o7 << whose.shift)
    return permissions.contains { (preview($0).mode.rawValue & mask) != ($0.mode.rawValue & mask) }
  }

  private static func onOff(_ on: Bool) -> String {
    on ? String(localized: "on") : String(localized: "off")
  }
}
