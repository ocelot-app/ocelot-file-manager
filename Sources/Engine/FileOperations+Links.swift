import Foundation

/// Creating aliases and symbolic links, repairing both. Aliases
/// are named "name alias", the system's convention; a symbolic link (Edit ▸ Paste as
/// Symbolic Link) keeps the target's name. Collisions get keep-both numbers.
extension FileOperations {
  /// A symlink target longer than this is refused (the kernel's PATH_MAX).
  public static let maxLinkTargetLength = 1_024

  /// A Finder alias file in `dir` for `target` (follows the target through
  /// renames and moves).
  public func createAlias(to target: URL, in dir: URL) throws -> URL {
    let name = String(localized: "\(target.lastPathComponent) alias")
    let wanted = dir.appendingPathComponent(name)
    // The whole name is the stem, as for a folder: a second alias is
    // "x.pdf alias 2", never "x 2.pdf alias".
    let alias = KeepBothNamer.uniqueURL(for: wanted, in: dir, isDirectory: true) {
      FSIdentity.exists($0)
    }
    let data = try target.bookmarkData(
      options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
    try URL.writeBookmarkData(data, to: alias)
    return alias
  }

  /// A symbolic link in `dir` to `target`'s absolute path, named like the
  /// target ("name 2" when that name is taken — e.g. pasted beside it).
  /// Absolute, so the link keeps working when it is moved; it does not
  /// follow the target through renames (an alias does).
  public func createSymbolicLink(to target: URL, in dir: URL) throws -> URL {
    let destination = target.standardizedFileURL.path
    try Self.validate(linkTarget: destination)
    let wanted = dir.appendingPathComponent(target.lastPathComponent)
    let link = KeepBothNamer.uniqueURL(for: wanted, in: dir, isDirectory: false) {
      FSIdentity.exists($0)
    }
    try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: destination)
    return link
  }

  /// Points the alias at `original` instead.
  /// The old alias goes to the Trash so Undo can bring it back.
  public func retargetAlias(_ alias: URL, to original: URL) throws -> (old: TrashRecord, new: URL) {
    let data = try original.bookmarkData(
      options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
    let old = try trashForReplacement(alias)
    do {
      try URL.writeBookmarkData(data, to: alias)
    } catch {
      throw restoreAfterFailedReplacement(old, at: alias, error)
    }
    return (old, alias)
  }

  /// The old link goes to the Trash first, so Undo can bring it back.
  private func trashForReplacement(_ link: URL) throws -> TrashRecord {
    guard let old = try trash([link]).first else {
      throw FileOperationError.partialTrash(
        done: [], failed: link, reason: String(localized: "The Trash returned no location."))
    }
    return old
  }

  /// The new link could not be made: the old one is put back. When even that
  /// fails, the error says it is in the Trash and carries its record, so the
  /// caller can offer Undo instead of the link silently disappearing.
  private func restoreAfterFailedReplacement(_ old: TrashRecord, at link: URL, _ error: Error)
    -> Error
  {
    do {
      _ = try moveItem(
        old.trashed, into: link.deletingLastPathComponent(), preferredName: link.lastPathComponent)
      return error
    } catch {
      return FileOperationError.partialTrash(
        done: [old], failed: link,
        reason: String(
          localized: "The link could not be changed, and the old one is still in the Trash."))
    }
  }

  /// Validates the text a user typed as a link target: non-empty, no NUL, within PATH_MAX.
  public static func validate(linkTarget: String) throws {
    guard !linkTarget.isEmpty, !linkTarget.contains("\0"),
      linkTarget.utf8.count <= maxLinkTargetLength
    else { throw FileOperationError.invalidName(linkTarget) }
  }

  /// Re-points `link` at `newTarget` (taken as typed: relative stays relative).
  /// The old link goes to the Trash so Undo can bring it back; returns the
  /// trash record and the new link (same name).
  public func retarget(_ link: URL, to newTarget: String) throws -> (old: TrashRecord, new: URL) {
    try Self.validate(linkTarget: newTarget)
    let old = try trashForReplacement(link)
    do {
      try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: newTarget)
    } catch {
      throw restoreAfterFailedReplacement(old, at: link, error)
    }
    return (old, link)
  }
}
