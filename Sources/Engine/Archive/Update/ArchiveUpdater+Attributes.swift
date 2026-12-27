import Foundation

/// The new archive is another file, so what the old one carried besides its
/// bytes is copied before the swap: permissions, flags, the access list,
/// extended attributes (tags, the quarantine mark, a custom icon) and the
/// creation date. The modification date is the moment of the update.
extension ArchiveUpdater {
  /// A FAT volume keeps dates in steps of this many seconds.
  private static let coarsestDateStep: TimeInterval = 2

  static func carryAttributes(from old: URL, to new: URL) throws {
    let before = FSIdentity.Fingerprint.of(old)
    // On a volume that keeps no owners or flags this fails in part; what it
    // must not lose is checked below.
    _ = copyfile(old.path, new.path, nil, copyfile_flags_t(COPYFILE_METADATA))
    if let mark = try QuarantineMark.properties(of: old),
      try QuarantineMark.properties(of: new) == nil
    {
      // Without the mark, what is extracted later would open unchecked.
      try QuarantineMark.put(mark, on: new)
    }
    let created = (try? old.resourceValues(forKeys: [.creationDateKey]))?.creationDate
    var values = URLResourceValues()
    values.creationDate = created
    values.contentModificationDate = Date()
    var target = new
    try? target.setResourceValues(values)
    // Caches know an archive by its date and size: the new one must differ
    // even on a volume with coarse dates and with an equal size.
    guard let before, let was = before.modified, let after = FSIdentity.Fingerprint.of(new),
      let now = after.modified, after.size == before.size, now <= was
    else { return }
    values = URLResourceValues()
    values.contentModificationDate = was.addingTimeInterval(coarsestDateStep)
    try? target.setResourceValues(values)
  }
}
