import Foundation

/// The colon-separated paths AppleScript calls "text" for a file
/// ("Macintosh HD:Users:me:report.pdf"), from POSIX paths and back to the
/// volume they start on. A colon inside a name is a slash in this form, as
/// the system shows such names. Pure string work: the caller knows the
/// startup disk's name and which paths are folders.
public enum HFSPath {
  /// Mounted volumes other than the startup disk sit here, one folder each.
  static let volumesFolder = "/Volumes/"

  public static func string(for url: URL, isFolder: Bool, startupDiskName: String) -> String {
    let (volume, components) = split(url.standardizedFileURL.path, startupDiskName: startupDiskName)
    let names = [volume] + components.map { $0.replacingOccurrences(of: ":", with: "/") }
    let joined = names.joined(separator: ":")
    return isFolder || components.isEmpty ? joined + ":" : joined
  }

  /// Whether `path` is the top of a volume: "/" or a folder directly in /Volumes.
  public static func isVolumeRoot(_ path: String) -> Bool {
    if path == "/" { return true }
    guard path.hasPrefix(volumesFolder) else { return false }
    let rest = path.dropFirst(volumesFolder.count)
    return !rest.isEmpty && !rest.dropLast(rest.hasSuffix("/") ? 1 : 0).contains("/")
  }

  /// The volume's name (its folder in /Volumes, or the startup disk) and the
  /// path's components below it.
  static func split(_ path: String, startupDiskName: String) -> (String, [String]) {
    let components = path.split(separator: "/").map(String.init)
    if path.hasPrefix(volumesFolder), components.count >= 2 {
      return (components[1], Array(components.dropFirst(2)))
    }
    return (startupDiskName, components)
  }
}
