import Foundation

/// Cached formatters — never create one per row: a listing has tens of thousands.
@MainActor
enum Formatters {
  static let fileSize: ByteCountFormatter = {
    let f = ByteCountFormatter()
    f.countStyle = .file
    return f
  }()

  static let dateTime: DateFormatter = {
    let f = DateFormatter()
    f.dateStyle = .short
    f.timeStyle = .short
    return f
  }()

  /// "1.2 GB" for a byte count, like the Size column.
  static func byteCount(_ bytes: Int64) -> String { fileSize.string(fromByteCount: bytes) }

  static func size(of item: FileItem) -> String {
    guard !item.isDirectory, let size = item.size else { return "—" }
    return fileSize.string(fromByteCount: size)
  }

  static func modified(of item: FileItem) -> String {
    date(item.modified)
  }

  /// "—" where the date was not read or does not exist.
  static func date(_ date: Date?) -> String {
    guard let date else { return "—" }
    return dateTime.string(from: date)
  }
}
