import Foundation

/// tar and its compressed forms. The tar stream is rewritten and compared
/// by `TarUpdater`; a compressed archive is then made from the finished
/// stream by the system's `tar`, and must decompress to exactly that stream.
extension ArchiveUpdater {
  func rewriteTar(
    _ new: URL, plan: Plan, file: URL, modified: Date, staging: URL, meter: ProgressMeter
  ) throws -> ArchiveEntryMark {
    let compression = Self.compression(of: plan.format)
    // bzip2 has no reader in the system's frameworks: the tool unpacks it first.
    var unpacked: URL?
    if plan.format == .tarBzip2 {
      let plain = staging.appendingPathComponent("old.tar")
      try ArchiveUpdateTools.decompressBzip2(plan.archive, to: plain)
      unpacked = plain
    }
    func openOld() throws -> any ByteSource {
      if let unpacked { return try FileByteSource(url: unpacked) }
      return try Self.source(of: plan.archive, format: plan.format)
    }
    let stream = compression == nil ? new : staging.appendingPathComponent("new.tar")
    var old = try openOld()
    let outcome = try TarUpdater.rewrite(
      &old, replacing: plan.entry.path, with: file, modified: modified, to: stream,
      progress: meter.add)
    var again = try openOld()
    let mark = try TarUpdater.check(
      stream, against: &again, outcome: outcome, file: file, progress: meter.add)
    guard let compression else { return mark }
    if let unpacked { try FileManager.default.removeItem(at: unpacked) }
    try ArchiveUpdateTools.compress(stream, to: new, as: compression, in: staging)
    guard try Self.digestOfStream(in: new, format: plan.format) == outcome.digest else {
      throw ArchiveUpdateError.checkFailed("compressed archive")
    }
    try FileManager.default.removeItem(at: stream)
    // tar.bz2 is the one tar that the system tool lists for the reader.
    guard plan.format == .tarBzip2 else { return mark }
    return try Self.markAsListed(plan.entry.path, in: new)
  }

  private static func compression(of format: ArchiveFormat) -> ArchiveUpdateTools.Compression? {
    switch format {
    case .tarGzip: return .gzip
    case .tarXz: return .xz
    case .tarBzip2: return .bzip2
    case .zip, .tar, .sevenZip, .rar, .other: return nil
    }
  }

  private static func source(of archive: URL, format: ArchiveFormat) throws -> any ByteSource {
    switch format {
    case .tarGzip:
      return try DecompressingByteSource(url: archive, algorithm: .zlib, skippingGzipHeader: true)
    case .tarXz:
      return try DecompressingByteSource(url: archive, algorithm: .lzma, skippingGzipHeader: false)
    case .zip, .tar, .tarBzip2, .sevenZip, .rar, .other:
      return try FileByteSource(url: archive)
    }
  }

  private static func digestOfStream(in archive: URL, format: ArchiveFormat) throws -> Data {
    if format == .tarBzip2 { return try ArchiveUpdateTools.digestOfBzip2(archive) }
    var source = try source(of: archive, format: format)
    return try TarUpdater.digest(of: &source)
  }
}
