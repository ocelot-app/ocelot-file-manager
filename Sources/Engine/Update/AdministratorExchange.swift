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

  /// What root is asked to do.
  public struct Request: Equatable, Sendable {
    public let installed: URL
    public let new: URL
    public let version: AppVersion
    /// The code requirement the new app must meet, as `codesign` reads it.
    public let requirement: String

    public init(installed: URL, new: URL, version: AppVersion, requirement: String) {
      self.installed = installed
      self.new = new
      self.version = version
      self.requirement = requirement
    }
  }

  /// Runs as root. The new app waited in a folder of the user's while the
  /// password was typed, so any program of the user could have changed it:
  /// it is copied into a folder only root may open, and the copy is what is
  /// checked and installed. The copy gets the owner of the installed app and
  /// loses whatever would let anyone else change it or run it as its owner;
  /// a move would leave the app to the account that updated it.
  ///
  /// Until the copy has passed, the installed app is not touched. The swap
  /// is two renames on one volume, and a failed second one puts the previous
  /// app back. After it the update is done: a leftover does not make it fail.
  /// Root stays inside its folder and names things from there, since the
  /// folder's own name may be in a place that the user can change.
  static let script = """
    set -eu
    installed=$1
    new=$2
    requirement=$3
    version=$4
    owner=$(/usr/bin/stat -f %u:%g -- "$installed")
    aside=$(/usr/bin/mktemp -d "$(/usr/bin/dirname "$installed")/.ocelot-previous.XXXXXX")
    cd -- "$aside"
    leave() { cd /; /bin/rmdir -- "$aside" || :; }
    give_up() { /bin/rm -rf -- new.app || :; leave; exit 1; }
    /usr/bin/ditto --noacl "$new" new.app || give_up
    /usr/bin/chflags -R 0 new.app || give_up
    /usr/sbin/chown -R -P "$owner" new.app || give_up
    /bin/chmod -R -N new.app || give_up
    /bin/chmod -R u-s,g-ws,o-w new.app || give_up
    /usr/bin/codesign --verify --deep --strict -R "=$requirement" new.app || give_up
    found=$(/usr/bin/plutil -extract CFBundleShortVersionString raw -o - \
      new.app/Contents/Info.plist) || give_up
    if [ "$found" != "$version" ]; then echo "not version $version" >&2; give_up; fi
    /bin/mv -- "$installed" previous.app || give_up
    if ! /bin/mv -- new.app "$installed"; then
      /bin/mv -- previous.app "$installed"
      give_up
    fi
    /usr/bin/chflags -R 0 previous.app || :
    /bin/rm -rf -- previous.app || :
    leave
    """

  /// The paths and the prompt reach the script as arguments, quoted by
  /// AppleScript itself: nothing in them is ever read as code. One line per
  /// statement, so the script holds nothing but ASCII.
  static let appleScript = """
    on run argv
    set command to "/bin/sh -c " & quoted form of (item 1 of argv) & " ocelot-update"
    repeat with position from 3 to count of argv
    set command to command & " " & quoted form of (item position of argv)
    end repeat
    do shell script command with prompt (item 2 of argv) with administrator privileges
    end run
    """
  /// The prompt is in the user's language: osascript must read its
  /// arguments as UTF-8, not in the C locale the other tools run in.
  private static let environment = ["LANG": "en_US.UTF-8", "LC_ALL": "en_US.UTF-8"]

  /// Replaces the installed app with the new one, after macOS has asked for
  /// an administrator's password. Blocks until the dialog is answered.
  public static func exchange(_ request: Request) throws {
    // The dialog adds the system's own line asking for the name and password.
    let prompt = String(
      localized: "Ocelot File Manager wants to install version \(request.version.description).")
    let arguments = try osascriptArguments(request, prompt: prompt)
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
  static func osascriptArguments(_ request: Request, prompt: String) throws -> [String] {
    for app in [request.installed, request.new] {
      guard app.isFileURL, app.path.hasPrefix("/"), app.pathExtension == "app" else {
        throw UpdateError.installFailed("not an app: \(app.path)")
      }
    }
    return ["-e", appleScript, script, prompt] + scriptArguments(request)
  }

  static func scriptArguments(_ request: Request) -> [String] {
    [
      request.installed.path, request.new.path, request.requirement, request.version.description,
    ]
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
