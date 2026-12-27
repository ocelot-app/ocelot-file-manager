import Foundation

/// A folder that a merge emptied and removed, with all that made it more
/// than its name: tags, icon, permissions, creation date and the system's
/// own files in it. Undo makes the folder again from this, so an empty
/// folder does not have to wait in the Trash.
public struct EmptiedFolder: Equatable, Sendable {
  public let url: URL
  private let traits: Traits
  private let noise: [NoiseFile]

  /// What an entry carries besides its contents.
  fileprivate struct Traits: Equatable, Sendable {
    let group: gid_t
    let created: Date?
    let permissions: PermissionSnapshot
    let attributes: [String: Data]
  }

  /// One of `OperationEngine.shellNoise`: `.DS_Store` holds the folder's
  /// look, `Icon\r` its icon.
  fileprivate struct NoiseFile: Equatable, Sendable {
    let name: String
    let contents: Data
    let traits: Traits
  }

  /// Nil when the folder could not be made again as it is: it belongs to
  /// another user, or something in it cannot be read or is far too large.
  /// The caller must keep such a folder. Blocking.
  public init?(remembering url: URL) {
    guard url.isFileURL, let traits = Traits(of: url),
      let names = try? FileManager.default.contentsOfDirectory(atPath: url.path)
    else { return nil }
    var noise: [NoiseFile] = []
    for name in names {
      guard OperationEngine.shellNoise.contains(name),
        let file = NoiseFile(name: name, in: url)
      else { return nil }
      noise.append(file)
    }
    self.url = FileOperations.spelledOnDisk(url)
    self.traits = traits
    self.noise = noise
  }

  /// The folder again at its place, which must be free. Only making it can
  /// fail: a volume that refuses a tag must not keep the files from coming
  /// back into it. Blocking.
  func remake() throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    putNoiseBack()
    traits.apply(to: url)
  }

  /// The system's files that are missing in the folder; one there now is newer.
  func putNoiseBack() {
    for file in noise {
      let place = url.appendingPathComponent(file.name)
      guard !FSIdentity.exists(place) else { continue }
      do {
        try file.contents.write(to: place, options: .withoutOverwriting)
        file.traits.apply(to: place)
      } catch {
        NSLog("EmptiedFolder: %@ not put back: %@", place.path, "\(error)")
      }
    }
  }
}

extension EmptiedFolder.NoiseFile {
  /// More than any `.DS_Store` or icon takes: Undo keeps this in memory.
  private static let maxBytes = 4 * 1_024 * 1_024

  fileprivate init?(name: String, in folder: URL) {
    let url = folder.appendingPathComponent(name)
    var info = stat()
    guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
      info.st_size <= Self.maxBytes,
      let contents = try? Data(contentsOf: url), let traits = EmptiedFolder.Traits(of: url)
    else { return nil }
    self.init(name: name, contents: contents, traits: traits)
  }
}

extension EmptiedFolder.Traits {
  fileprivate init?(of url: URL) {
    var info = stat()
    guard lstat(url.path, &info) == 0, info.st_uid == geteuid(),
      let permissions = try? PermissionService().read(url).snapshot,
      let attributes = Self.attributes(of: url)
    else { return nil }
    let born = info.st_birthtimespec
    let seconds =
      TimeInterval(born.tv_sec) + TimeInterval(born.tv_nsec) / TimeInterval(NSEC_PER_SEC)
    self.init(
      group: info.st_gid, created: born.tv_sec > 0 ? Date(timeIntervalSince1970: seconds) : nil,
      permissions: permissions, attributes: attributes)
  }

  /// Nil when one cannot be read: a tag lost without a word is worse than
  /// an empty folder in the Trash.
  private static func attributes(of url: URL) -> [String: Data]? {
    let size = listxattr(url.path, nil, 0, XATTR_NOFOLLOW)
    if size < 0 { return errno == ENOTSUP ? [:] : nil }
    var buffer = [CChar](repeating: 0, count: size)
    let read = listxattr(url.path, &buffer, size, XATTR_NOFOLLOW)
    guard read == size else { return nil }
    var attributes: [String: Data] = [:]
    for bytes in buffer.split(separator: 0) {
      let name = String(decoding: bytes.map(UInt8.init(bitPattern:)), as: UTF8.self)
      guard let value = try? CustomIcons.xattr(name, of: url.path) else { return nil }
      attributes[name] = value
    }
    return attributes
  }

  /// Permissions last: they may forbid the rest. Each part by itself, since
  /// macOS keeps some attributes to itself and a volume may lack others.
  fileprivate func apply(to url: URL) {
    for (name, value) in attributes {
      do {
        try CustomIcons.setXattr(name, value, on: url.path)
      } catch {
        NSLog("EmptiedFolder: %@ of %@ not put back: %@", name, url.path, "\(error)")
      }
    }
    if let created {
      try? FileManager.default.setAttributes([.creationDate: created], ofItemAtPath: url.path)
    }
    // Not a member of that group: the folder keeps its parent's, as any new one.
    _ = lchown(url.path, uid_t.max, group)
    do {
      try PermissionService().restore(permissions, at: url)
    } catch {
      NSLog("EmptiedFolder: permissions of %@ not put back: %@", url.path, "\(error)")
    }
  }
}
