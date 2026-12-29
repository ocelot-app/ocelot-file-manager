import Foundation

/// One archive opened for reading. Readers are value types bound to a file;
/// listing never extracts, extraction streams to disk and is cancellable.
protocol ArchiveReader: Sendable {
  init(fileURL: URL) throws
  func readEntries() throws -> [ArchiveEntry]
  /// Writes the entry's bytes to `destination` (created or truncated). Throws
  /// `ArchiveReadError.passwordRequired` / `.wrongPassword` for protected entries.
  func extract(
    _ entry: ArchiveEntry, to destination: URL, password: String?,
    progress: (Int64) -> Void) throws
  /// Several entries, in the order that suits the backend (one pass for tar).
  /// `destination(entry)` decides where each one lands; directories are skipped.
  func extract(
    _ entries: [ArchiveEntry], password: String?, destination: (ArchiveEntry) -> URL,
    progress: (Int64) -> Void) throws
  /// Every file of `entries` at its path under `folder`, which is new and
  /// empty, so a backend whose tool writes on its own may write straight
  /// into it: there is nothing there to overwrite.
  func extractAll(
    _ entries: [ArchiveEntry], into folder: URL, password: String?,
    progress: (Int64) -> Void) throws
}

extension ArchiveReader {
  func extractAll(
    _ entries: [ArchiveEntry], into folder: URL, password: String?,
    progress: (Int64) -> Void
  ) throws {
    try extract(
      entries, password: password, destination: { folder.appendingPathComponent($0.path) },
      progress: progress)
  }

  func extract(
    _ entries: [ArchiveEntry], password: String?, destination: (ArchiveEntry) -> URL,
    progress: (Int64) -> Void
  ) throws {
    for entry in entries where !entry.isDirectory {
      try Task.checkCancellation()
      try extract(entry, to: destination(entry), password: password, progress: progress)
    }
  }
}

enum ArchiveReaders {
  /// Picks the backend for a file by its magic bytes (extension as fallback).
  static func open(_ fileURL: URL) throws -> (format: ArchiveFormat, reader: any ArchiveReader) {
    let format = try ArchiveFormat.detect(fileURL: fileURL)
    switch format.backend {
    case .zip: return (format, try ZipReader(fileURL: fileURL))
    case .tar: return (format, try TarReader(fileURL: fileURL, format: format))
    case .tool: return (format, try ProcessArchiveReader(fileURL: fileURL, format: format))
    }
  }
}

/// Shared by every backend: create the parent folder, then write chunks with a
/// hard cap (a lying header must not fill the disk).
struct ExtractionSink {
  private let handle: FileHandle
  private let destination: URL
  private let declaredSize: Int64
  /// Writing stops with an error past this many bytes.
  private let limit: Int64
  /// When set, the entry may end larger than declared by whole multiples of it.
  private let wrap: Int64?
  /// Watches what grows past the declared size; set only with `wrap`.
  private let reserve: StartupDiskReserve?
  private var nextGrowthCheck: Int64
  private(set) var written: Int64 = 0

  /// Exactly `declaredSize` bytes.
  init(destination: URL, declaredSize: Int64) throws {
    try self.init(
      destination: destination, declaredSize: declaredSize, limit: declaredSize, wrap: nil,
      reserve: nil)
  }

  /// For a size a writer kept in fewer bits than it needed (zip without
  /// ZIP64): the entry may be larger than declared by multiples of `wrap`,
  /// never more than `limit` bytes, and never into `reserve`.
  init(
    destination: URL, declaredSize: Int64, wrappingEvery wrap: Int64, upTo limit: Int64,
    reserve: StartupDiskReserve = .system
  ) throws {
    try self.init(
      destination: destination, declaredSize: declaredSize, limit: max(limit, declaredSize),
      wrap: wrap, reserve: reserve)
  }

  private init(
    destination: URL, declaredSize: Int64, limit: Int64, wrap: Int64?,
    reserve: StartupDiskReserve?
  ) throws {
    let fm = FileManager.default
    try fm.createDirectory(
      at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
    // A file from an earlier run is written anew. A folder is never removed
    // to make room for a file: it can hold files that were extracted before.
    let existing = try? fm.attributesOfItem(atPath: destination.path)[.type] as? FileAttributeType
    if existing == .typeDirectory {
      throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: destination.path])
    }
    if existing != nil { try fm.removeItem(at: destination) }
    guard fm.createFile(atPath: destination.path, contents: nil) else {
      throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: destination.path])
    }
    handle = try FileHandle(forWritingTo: destination)
    self.destination = destination
    self.declaredSize = declaredSize
    self.limit = limit
    self.wrap = wrap
    self.reserve = reserve
    nextGrowthCheck = declaredSize
  }

  mutating func write(_ data: Data) throws {
    guard Int64(data.count) <= limit - written else {
      throw ArchiveReadError.integrity("entry is larger than its header declares")
    }
    try handle.write(contentsOf: data)
    written += Int64(data.count)
    try checkGrowth()
  }

  /// Past the declared size the entry grows on trust: the first byte over
  /// it is checked, then every `checkInterval`.
  private mutating func checkGrowth() throws {
    guard let reserve, written > declaredSize, written > nextGrowthCheck else { return }
    nextGrowthCheck = written + reserve.checkInterval
    guard reserve.allowsGrowth(at: destination) else {
      throw ArchiveReadError.wouldFillStartupDisk
    }
  }

  /// Closes the file and throws when the size is not the declared one (or,
  /// when wrapping, not the declared one plus whole multiples of the wrap).
  func closeCheckingSize() throws {
    try handle.close()
    if written == declaredSize { return }
    if let wrap, written > declaredSize, (written - declaredSize) % wrap == 0 { return }
    throw ArchiveReadError.integrity("expected \(declaredSize) bytes, got \(written)")
  }
}
