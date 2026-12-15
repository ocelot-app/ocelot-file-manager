import Foundation

/// The `ocelot` command: a tiny shell script that hands paths to
/// the app with `open`. Installed into a folder the user owns (`~/bin`);
/// never `/usr/local`, never a shell profile.
public enum CommandLineTool {
  public static let name = "ocelot"
  /// Marks the file as ours: only such a file is ever replaced.
  public static let marker = "# Installed by Ocelot."

  public enum InstallError: Error, Equatable {
    /// A different `ocelot` already lives there; it is left alone.
    case occupied(URL)
  }

  public enum Status: Equatable, Sendable {
    case notInstalled
    case installed
    /// Ours, from another build or bundle id: Install updates it.
    case outdated
    /// Someone else's file of the same name.
    case occupied
  }

  public static var defaultDirectory: URL {
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("bin", isDirectory: true)
  }

  /// Paths starting with "-" are passed as "./-name" so `open` never reads them
  /// as options; no path means the current folder.
  public static func script(bundleIdentifier: String) -> String {
    // A bundle id is letters, digits, "." and "-"; anything else never reaches the shell.
    let bundleID = String(
      bundleIdentifier.filter {
        $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-")
      })
    return """
      #!/bin/sh
      \(marker)
      # Opens folders in Ocelot and shows files selected in their folder.
      # Usage: ocelot [path ...]   (no path: the current folder)
      [ $# -eq 0 ] && set -- .
      count=$#
      for arg do
        case $arg in -*) arg="./$arg" ;; esac
        set -- "$@" "$arg"
      done
      shift "$count"
      exec /usr/bin/open -b \(bundleID) "$@"

      """
  }

  public static func status(in directory: URL = defaultDirectory, bundleIdentifier: String)
    -> Status
  {
    let file = directory.appendingPathComponent(name)
    guard let existing = try? String(contentsOf: file, encoding: .utf8) else {
      return FSIdentity.exists(file) ? .occupied : .notInstalled
    }
    if existing == script(bundleIdentifier: bundleIdentifier) { return .installed }
    return existing.contains(marker) ? .outdated : .occupied
  }

  /// Writes the script (mode 755), creating `directory` if needed. Blocking.
  @discardableResult
  public static func install(into directory: URL = defaultDirectory, bundleIdentifier: String)
    throws -> URL
  {
    let file = directory.appendingPathComponent(name)
    if status(in: directory, bundleIdentifier: bundleIdentifier) == .occupied {
      throw InstallError.occupied(file)
    }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data(script(bundleIdentifier: bundleIdentifier).utf8).write(to: file, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    return file
  }
}
