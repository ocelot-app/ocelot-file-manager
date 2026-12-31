import Foundation

/// What a server says a file is at one moment: enough to tell later whether
/// someone else has written it since.
struct RemoteVersion: Codable, Equatable, Sendable {
  var etag: String?
  var size: Int64?
  var modified: Date?

  private static let weakPrefix = "W/"

  /// The ETag for `If-Match`, which never accepts a weak one (RFC 7232).
  var strongETag: String? {
    guard let etag, !etag.hasPrefix(Self.weakPrefix) else { return nil }
    return etag
  }

  /// True when the two certainly name different content: by ETag when both
  /// have one, else by the size and the date both have. Versions with
  /// nothing to compare count as the same: a server that tells nothing
  /// about its files cannot be asked whether one changed.
  func differs(from other: RemoteVersion) -> Bool {
    if let mine = etag, let theirs = other.etag {
      return Self.opaque(mine) != Self.opaque(theirs)
    }
    if let mine = size, let theirs = other.size, mine != theirs { return true }
    if let mine = modified, let theirs = other.modified, mine != theirs { return true }
    return false
  }

  /// A weak and a strong ETag of one file differ only in the prefix.
  private static func opaque(_ etag: String) -> String {
    etag.hasPrefix(weakPrefix) ? String(etag.dropFirst(weakPrefix.count)) : etag
  }
}

/// What must hold on the server for a file to be written there.
enum RemoteWriteCondition: Equatable, Sendable {
  /// The file is still the version named: nobody wrote it meanwhile.
  case unchanged(RemoteVersion)
  /// Nothing is at the address.
  case absent
}

/// A server whose files can be opened in another app and written back: it
/// tells a file's version, and replaces a file only while a condition holds.
protocol RemoteEditingProvider: FileSystemProvider {
  /// The version of the file at `url`; `RemoteError.notFound` when there is none.
  func version(of url: URL) async throws -> RemoteVersion
  /// Writes `local` to `url`. A condition that does not hold throws
  /// `RemoteError.changedMeanwhile` (the file was written since) or
  /// `RemoteError.exists` (the address was free and no longer is), and the
  /// server keeps what it has. A server may not check the condition, so the
  /// caller reads the version first. Returns the ETag the server gave the
  /// file written, when its answer names one.
  @discardableResult
  func store(_ local: URL, at url: URL, when condition: RemoteWriteCondition) async throws
    -> String?
}
