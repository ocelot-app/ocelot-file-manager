import AppKit

/// Starts the new version once this process is gone. A shell outlives the
/// app, waits for it to exit, removes what the update left behind and opens
/// the app at the same path.
enum UpdateRelauncher {
  /// The paths are arguments, never part of the text: nothing in them is
  /// read as shell. The wait is bounded (300 × 0.2 s), so a quit that hangs
  /// cannot keep a shell alive for good.
  private static let script = """
    i=0
    while /bin/kill -0 "$1" 2>/dev/null && [ "$i" -lt 300 ]; do /bin/sleep 0.2; i=$((i+1)); done
    if [ -n "$3" ]; then /bin/rm -rf -- "$3"; fi
    /usr/bin/open "$2"
    """

  /// `leftovers` is the update's staging folder, which now holds the previous version.
  @MainActor
  static func relaunch(app: URL, leftovers: URL) {
    relaunch(
      app: app, leftovers: leftovers, start: { try $0.run() },
      tellUser: showReopenAlert,
      quit: {
        // The relaunch is asked for from a main-actor task. AppKit's quit waits
        // in a nested event loop for the app's reply, which main-actor tasks
        // deliver, and none can run while the task that asked is still running:
        // the quit must start from the run loop, outside any task.
        NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
      })
  }

  /// The new version is already in place when this runs. If the shell cannot
  /// start (a managed Mac may forbid it), the app would close and not come
  /// back: the user is told to open it again before it quits.
  @MainActor
  static func relaunch(
    app: URL, leftovers: URL, start: (Process) throws -> Void, tellUser: () -> Void,
    quit: () -> Void
  ) {
    let shell = Process()
    shell.executableURL = URL(fileURLWithPath: "/bin/sh")
    shell.arguments = [
      "-c", script, "ocelot-relaunch", String(ProcessInfo.processInfo.processIdentifier),
      app.path, leftovers.path,
    ]
    shell.standardInput = FileHandle.nullDevice
    shell.standardOutput = FileHandle.nullDevice
    shell.standardError = FileHandle.nullDevice
    do {
      try start(shell)
    } catch {
      NSLog("Update: the relaunch helper did not start: %@", String(describing: error))
      tellUser()
    }
    quit()
  }

  @MainActor
  private static func showReopenAlert() {
    let alert = NSAlert()
    alert.messageText = String(localized: "The update is installed")
    alert.informativeText = String(
      localized: "Ocelot could not reopen by itself. Open it again to use the new version.")
    alert.addButton(withTitle: String(localized: "OK"))
    alert.runModal()
  }
}
