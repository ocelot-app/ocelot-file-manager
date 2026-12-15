import Foundation
import Observation

/// Settings ▸ Access & Startup ▸ Command line tool: installs `ocelot` into
/// `~/bin` (or shows the script to copy). The file work runs off the main actor.
@MainActor
@Observable
final class CommandLineToolModel {
  let directory: URL
  let bundleID: String
  private(set) var status: CommandLineTool.Status = .notInstalled
  /// The last install's outcome, shown under the button.
  private(set) var message: String?

  init(directory: URL = CommandLineTool.defaultDirectory, bundleID: String = AppIdentity.bundleID) {
    self.directory = directory
    self.bundleID = bundleID
  }

  var script: String { CommandLineTool.script(bundleIdentifier: bundleID) }

  /// "~/bin/ocelot".
  var displayPath: String {
    (directory.appendingPathComponent(CommandLineTool.name).path as NSString)
      .abbreviatingWithTildeInPath
  }

  func refresh() async {
    let directory = directory
    let bundleID = bundleID
    status = await Task.detached {
      CommandLineTool.status(in: directory, bundleIdentifier: bundleID)
    }.value
  }

  func install() async {
    let directory = directory
    let bundleID = bundleID
    let outcome = await Task.detached { () -> String? in
      do {
        try CommandLineTool.install(into: directory, bundleIdentifier: bundleID)
        return nil
      } catch CommandLineTool.InstallError.occupied {
        return String(
          localized: "Another file is already there; it was left alone. Copy the script instead.")
      } catch {
        return error.localizedDescription
      }
    }.value
    message = outcome ?? String(localized: "Installed. Try `ocelot .` in Terminal.")
    await refresh()
  }
}
