import Foundation

/// Puts the new version in place when the installed app belongs to another
/// account or sits in a folder this account may not change: macOS asks for an
/// administrator's name and password, and a root shell swaps the two apps.
public enum AdministratorExchange {
  /// The password dialog waits for a person; past this the request is
  /// withdrawn, so a dialog left alone cannot keep the update open for good.
  static let timeout: TimeInterval = 10 * 60
  /// AppleScript's "User canceled." error, as osascript prints it.
  private static let cancelMarker = "(-128)"

  /// Runs as root. The new app is taken first, into a folder only root may
  /// open beside the installed one: when that fails (another volume, a
  /// refused read) the installed app has not been touched. The swap is then
  /// two renames on one volume, and a failed second one puts the previous
  /// app back. It is removed in root's folder: root never deletes anything
  /// inside a folder the user can change.
  static let script = """
    set -eu
    installed=$1
    new=$2
    aside=$(/usr/bin/mktemp -d "$(/usr/bin/dirname "$installed")/.ocelot-previous.XXXXXX")
    give_up() { /bin/rm -rf -- "$aside/new.app"; /bin/rmdir -- "$aside"; exit 1; }
    /bin/mv -- "$new" "$aside/new.app" || give_up
    /bin/mv -- "$installed" "$aside/previous.app" || give_up
    if ! /bin/mv -- "$aside/new.app" "$installed"; then
      /bin/mv -- "$aside/previous.app" "$installed"
      give_up
    fi
    /bin/rm -rf -- "$aside"
    """

  /// The paths and the prompt reach the script as arguments, quoted by
  /// AppleScript itself: nothing in them is ever read as code. One line per
  /// statement, so the script holds nothing but ASCII.
  private static let appleScript = """
    on run argv
    set command to "/bin/sh -c " & quoted form of (item 1 of argv) & " ocelot-update"
    set command to command & " " & quoted form of (item 2 of argv)
    set command to command & " " & quoted form of (item 3 of argv)
    do shell script command with prompt (item 4 of argv) with administrator privileges
    end run
    """
  /// The prompt is in the user's language: osascript must read its
  /// arguments as UTF-8, not in the C locale the other tools run in.
  private static let environment = ["LANG": "en_US.UTF-8", "LC_ALL": "en_US.UTF-8"]

  /// Replaces `installed` with `new`, after macOS has asked for an
  /// administrator's password. Blocks until the dialog is answered.
  public static func exchange(installed: URL, with new: URL, version: AppVersion) throws {
    // The dialog adds the system's own line asking for the name and password.
    let prompt = String(
      localized: "Ocelot File Manager wants to install version \(version.description).")
    let arguments = try osascriptArguments(installed: installed, new: new, prompt: prompt)
    let result: ToolRunner.Result
    do {
      result = try ToolRunner.run(
        "/usr/bin/osascript", arguments: arguments, timeout: timeout, environment: environment)
    } catch {
      throw UpdateError.installFailed(error.localizedDescription)
    }
    if let error = outcome(status: result.status, stderr: result.stderr, timedOut: result.timedOut)
    {
      throw error
    }
  }

  /// osascript's arguments; refuses paths that are not apps where the update put them.
  static func osascriptArguments(installed: URL, new: URL, prompt: String) throws -> [String] {
    for app in [installed, new] {
      guard app.isFileURL, app.path.hasPrefix("/"), app.pathExtension == "app" else {
        throw UpdateError.installFailed("not an app: \(app.path)")
      }
    }
    return ["-e", appleScript, script, installed.path, new.path, prompt]
  }

  /// Nil when the swap happened; the dialog cancelled is not a failure to report.
  static func outcome(status: Int32, stderr: String, timedOut: Bool) -> UpdateError? {
    if timedOut || stderr.contains(cancelMarker) { return .installCancelled }
    guard status == 0 else {
      NSLog("Update: the administrator's install failed (%d): %@", status, stderr)
      let reason = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
      return .installFailed(reason.isEmpty ? "osascript \(status)" : reason)
    }
    return nil
  }
}
