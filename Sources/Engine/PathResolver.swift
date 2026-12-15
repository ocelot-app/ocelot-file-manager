import Foundation

/// Resolves symbolic links in a path one component at a time WITHOUT ever
/// touching a network volume: before each `lstat` the prefix is checked
/// against the mount table, and the walk stops at the first network mount.
/// A link on a local disk that points into a dead SMB share therefore costs
/// nothing, even at launch — callers that need
/// the remote part probe it later with a NetworkIO timeout.
public enum PathResolver {
  public enum Failure: Equatable, Sendable {
    /// A component does not exist (a broken link ends here).
    case missing
    /// More than `maxHops` links on the way — a loop such as `a → b → a`.
    case cycle
    /// A component cannot be searched (no execute permission on a folder).
    case unreachable
  }

  public struct Resolution: Equatable, Sendable {
    /// The physical path reached (all local links resolved). When
    /// `reachesNetwork` is true, the part from the network mount on is
    /// left unresolved.
    public let path: String
    public let reachesNetwork: Bool
    public let failure: Failure?
  }

  /// The kernel gives up after this many links in one lookup (MAXSYMLINKS).
  public static let maxHops = 32

  /// `path` must be absolute. Relative link targets are joined to the folder
  /// they were found in and resolved against its PHYSICAL location, which is
  /// how the kernel follows them too (`..` after a link leaves the target).
  public static func resolve(_ path: String, mounts: MountTable) -> Resolution {
    var resolved = "/"
    var pending = components(of: path)
    var hops = 0
    while !pending.isEmpty {
      let component = pending.removeFirst()
      if component == "." || component.isEmpty { continue }
      if component == ".." {
        resolved = (resolved as NSString).deletingLastPathComponent
        continue
      }
      let candidate = resolved == "/" ? "/" + component : resolved + "/" + component
      if mounts.isNetwork(URL(fileURLWithPath: candidate)) {
        let rest = ([candidate] + pending).joined(separator: "/")
        return Resolution(path: rest, reachesNetwork: true, failure: nil)
      }
      var info = stat()
      guard lstat(candidate, &info) == 0 else {
        return Resolution(path: candidate, reachesNetwork: false, failure: failure(for: errno))
      }
      guard (info.st_mode & S_IFMT) == S_IFLNK else {
        resolved = candidate
        continue
      }
      hops += 1
      guard hops <= maxHops,
        let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: candidate)
      else {
        return Resolution(
          path: candidate, reachesNetwork: false, failure: hops > maxHops ? .cycle : .missing)
      }
      if destination.hasPrefix("/") { resolved = "/" }
      pending = components(of: destination) + pending
    }
    return Resolution(path: resolved, reachesNetwork: false, failure: nil)
  }

  private static func components(of path: String) -> [String] {
    path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
  }

  private static func failure(for code: Int32) -> Failure {
    switch code {
    case ENOENT, ENOTDIR: return .missing
    case ELOOP: return .cycle
    default: return .unreachable
    }
  }
}

extension MountTable.Cache {
  /// Like `isNetwork`, but also true when a symbolic link on the way leads onto
  /// a network volume (`~/share → /Volumes/share`). Touches local components
  /// only; still a syscall per component, so call it off the main actor.
  public func isNetworkResolvingLinks(_ url: URL) -> Bool {
    let table = snapshot
    if table.isNetwork(url) { return true }
    guard url.isFileURL else { return false }
    return PathResolver.resolve(url.standardizedFileURL.path, mounts: table).reachesNetwork
  }
}
