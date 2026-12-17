import Foundation

/// The system tool that reads 7z, rar and other formats runs confined: it
/// may write files only inside the folder it was given, or nowhere at all.
/// Names with `..` are already dropped from the listing and the tool refuses
/// them itself; confinement makes the kernel the last word, whatever the
/// archive or a future version of the tool does.
///
/// The profile texts are constants: the folder reaches them only as a `-D`
/// parameter, so no character in its name can change the policy.
enum ArchiveToolSandbox {
  /// Deprecated but shipped with every macOS. If a future system drops it,
  /// the tool runs as before, without this extra wall: the listing's
  /// checks and the per-file checks after extraction still hold.
  static let launcher = "/usr/bin/sandbox-exec"

  static let writingNowhere = """
    (version 1)
    (allow default)
    (deny file-write*)
    (allow file-write-data (literal "/dev/null"))
    """

  static let writingInFolder = """
    (version 1)
    (allow default)
    (deny file-write*)
    (allow file-write* (subpath (param "WRITABLE")))
    (allow file-write-data (literal "/dev/null"))
    """

  /// The executable and arguments that run `tool` confined. `writable` must
  /// exist: Seatbelt matches real paths, so it is resolved here.
  static func command(_ tool: String, arguments: [String], writable: URL? = nil) throws
    -> (executable: String, arguments: [String])
  {
    guard FileManager.default.isExecutableFile(atPath: launcher) else { return (tool, arguments) }
    guard let writable else {
      return (launcher, ["-p", writingNowhere, tool] + arguments)
    }
    let folder = try realPath(writable)
    return (launcher, ["-D", "WRITABLE=\(folder)", "-p", writingInFolder, tool] + arguments)
  }

  private static func realPath(_ url: URL) throws -> String {
    guard let resolved = realpath(url.path, nil) else {
      throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: url.path])
    }
    defer { free(resolved) }
    return String(cString: resolved)
  }
}
