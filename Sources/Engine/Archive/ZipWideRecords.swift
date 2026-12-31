import Foundation

/// Gives a zip that the system's archiver made the ZIP64 records it lacks.
/// The archiver keeps only the low 32 bits of a size or an offset and the
/// low 16 bits of the entry count, so other programs cannot open an archive
/// past 4 GB or 65 535 entries. The entries' data is right as it is: only
/// the directory at the end of the file is written again.
struct ZipWideRecords {
  /// What the sources tell about the archive before it is read.
  struct Survey {
    /// Files too large for a 32-bit size, by their path from the item
    /// compressed (its own name included). A deflated entry's real size is
    /// nowhere in the archive.
    var bigFiles: [String: Int64] = [:]
    var itemCount = 0
  }

  /// Values from here on go into ZIP64 fields; tests lower it.
  var wideFrom: UInt64 = 0xFFFF_FFFF

  enum Failure: Error, Equatable {
    /// An entry's data was not found where the archive must have it.
    case unreadable(String)
  }

  // MARK: The sources

  func survey(_ sources: [URL]) throws -> Survey {
    var survey = Survey()
    for source in sources {
      let name = source.lastPathComponent
      survey.itemCount += 1
      note(source, as: name, in: &survey)
      // Links are not followed, as the archiver does not follow them.
      guard let walk = FileManager.default.enumerator(atPath: source.path) else { continue }
      for case let path as String in walk {
        try Task.checkCancellation()
        survey.itemCount += 1
        guard let size = walk.fileAttributes?[.size] as? UInt64, size >= wideFrom else { continue }
        note(source.appendingPathComponent(path), as: name + "/" + path, in: &survey)
      }
    }
    return survey
  }

  private func note(_ file: URL, as path: String, in survey: inout Survey) {
    var status = stat()
    guard lstat(file.path, &status) == 0, status.st_mode & S_IFMT == S_IFREG,
      UInt64(status.st_size) >= wideFrom
    else { return }
    survey.bigFiles[path] = Int64(status.st_size)
  }

  /// The archiver may add an entry of attributes for each item, and one for
  /// each folder of such entries.
  private static let entriesPerItem = 3

  private func isNeeded(_ survey: Survey, fileSize: UInt64) -> Bool {
    let mayWrapCount =
      survey.itemCount * Self.entriesPerItem >= min(Int(ZipLayout.Field.wide16), Int(wideFrom))
    return !survey.bigFiles.isEmpty || fileSize >= wideFrom || mayWrapCount
  }

  // MARK: The archive

  /// Writes the directory of `archive` again where a number did not fit. The
  /// file is a staged one: a failure leaves it unusable, for the caller to remove.
  func add(to archive: URL, survey: Survey) throws {
    let reader = try ZipReader(fileURL: archive)
    guard isNeeded(survey, fileSize: reader.fileSize) else { return }
    let entries = try reader.readEntries()
    let handle = try FileHandle(forUpdating: archive)
    defer { try? handle.close() }
    let directory = try reader.locateCentralDirectory(handle)
    guard !directory.isZip64 else { return }
    try handle.seek(toOffset: directory.offset)
    guard let bytes = try handle.read(upToCount: Int(directory.size)),
      UInt64(bytes.count) == directory.size
    else { throw ArchiveReadError.truncated }
    let records = try ZipLayout.records(in: bytes)
    guard records.count == entries.count else { throw ArchiveReadError.corrupt("entry count") }

    var output = Data()
    for (record, entry) in zip(records, entries) {
      output.append(try wideRecord(record, entry: entry, survey: survey, handle, reader))
    }
    let end = ZipUpdater.endRecords(
      count: UInt64(records.count), directoryAt: directory.offset,
      directoryEnd: directory.offset + UInt64(output.count), old: nil, comment: Data(),
      wideFrom: wideFrom)
    try handle.truncate(atOffset: directory.offset)
    try handle.seek(toOffset: directory.offset)
    try handle.write(contentsOf: output + end)
    try handle.synchronize()
  }

  private func wideRecord(
    _ record: ZipLayout.Record, entry: ArchiveEntry, survey: Survey, _ handle: FileHandle,
    _ reader: ZipReader
  ) throws -> Data {
    guard case .zip(let offset, _, _, _, let compressed, _) = entry.locator,
      ZipReader.hasLocalHeader(handle, at: offset, named: entry.path, fileSize: reader.fileSize)
    else { throw Failure.unreadable(entry.path) }
    let size = UInt64(max(realSize(of: entry, survey: survey), 0))
    var wide = Data()
    if size >= wideFrom { wide.appendLE(size) }
    if compressed >= wideFrom { wide.appendLE(compressed) }
    if offset >= wideFrom { wide.appendLE(offset) }
    guard !wide.isEmpty else {
      return record.header + record.name + record.extra + record.comment
    }
    var header = record.header
    header.putLE(ZipUpdater.narrow(size, wideFrom: wideFrom), at: ZipLayout.Field.size)
    header.putLE(
      ZipUpdater.narrow(compressed, wideFrom: wideFrom), at: ZipLayout.Field.compressedSize)
    header.putLE(ZipLayout.Field.versionForZip64, at: ZipLayout.Field.versionNeeded)
    var extra = ZipExtra(record.extra)
    extra.fields.insert(.init(id: ZipLayout.Field.zip64ExtraID, data: wide), at: 0)
    return try ZipUpdater.assembled(
      header, record: record, extra: extra, offsetIsWide: offset >= wideFrom, offset: offset)
  }

  /// The size of the file the entry was made from, when that file is a big
  /// one and the bits the archive kept agree. The archiver puts a folder's
  /// name before the path in some cases, so the path is matched by its end.
  private func realSize(of entry: ArchiveEntry, survey: Survey) -> Int64 {
    let match = survey.bigFiles.first { path, size in
      (entry.path == path || entry.path.hasSuffix("/" + path))
        && size % Int64(ZipReader.wrapModulus) == entry.size % Int64(ZipReader.wrapModulus)
    }
    return match?.value ?? entry.size
  }
}
