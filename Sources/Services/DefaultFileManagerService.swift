import AppKit
import Foundation
import UniformTypeIdentifiers

/// "Make Ocelot the default file manager". Two system levers:
///  1. LaunchServices default handler for folders → `open ~/x`, `NSWorkspace.open(folderURL)`,
///     folder double-clicks in other apps open Ocelot.
///  2. The global `NSFileViewer` default → `NSWorkspace.selectFile(...)` /
///     `activateFileViewerSelecting(...)` ("Show in Finder" in browsers, editors,
///     Xcode…) target Ocelot, which then reveals the item.
/// Lever 2 writes the global defaults domain and is NOT possible from an App Sandbox.
/// Finder keeps the Desktop, the Dock, file dialogs and Spotlight's reveal: no
/// setting reaches those. Nothing here runs without a user click.
/// macOS may refuse lever 1 to every app but its own (26.7 calls the folder type
/// protected). Lever 2 works without it, so a refusal is a state to describe, not
/// an error: `Status.finderKeepsFolders`.
@MainActor
enum DefaultFileManagerService {
  private static let fileViewerKey = "NSFileViewer" as CFString

  /// The system's side of both levers. Tests pass their own: these settings
  /// belong to the user's whole session.
  struct System {
    var bundleID = AppIdentity.bundleID
    /// Who handled folders before Ocelot, kept so that "off" restores exactly that.
    var previousHandler: @MainActor () -> String? = {
      UserDefaults.standard.string(forKey: previousHandlerKey)
    }
    var rememberHandler: @MainActor (String) -> Void = {
      UserDefaults.standard.set($0, forKey: previousHandlerKey)
    }
    var folderHandler: @MainActor () -> String? = {
      NSWorkspace.shared.urlForApplication(toOpen: .folder).flatMap {
        Bundle(url: $0)?.bundleIdentifier
      }
    }
    var fileViewer: @MainActor () -> String? = {
      CFPreferencesCopyValue(
        fileViewerKey, kCFPreferencesAnyApplication,
        kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? String
    }
    var takeFolders: @MainActor (@escaping @Sendable (Error?) -> Void) -> Void = { completion in
      NSWorkspace.shared.setDefaultApplication(
        at: Bundle.main.bundleURL, toOpen: .folder, completion: completion)
    }
    /// Returns the text of the error, if any.
    var giveFolders: @MainActor (String) -> String? = { restoreFolderHandler($0) }
    var setFileViewer: @MainActor (String?) -> Void = { writeFileViewer($0) }
  }

  struct Status: Equatable {
    var handlesFolders: Bool
    var isFileViewer: Bool
    /// One switch for the user: on when any lever is set, so a half-applied state can be cleared.
    var isDefault: Bool { handlesFolders || isFileViewer }
    /// "Show in Finder" comes to Ocelot, folders opened by other apps do not.
    var finderKeepsFolders: Bool { isFileViewer && !handlesFolders }
  }

  static func status(of system: System = System()) -> Status {
    Status(
      handlesFolders: system.folderHandler() == system.bundleID,
      isFileViewer: system.fileViewer() == system.bundleID)
  }

  private static let previousHandlerKey = "previousFolderHandlerBundleID"

  /// Enable or restore the previous handler. Completion reports the resulting status and
  /// the text of an error that left the switch where it was.
  static func setDefault(
    _ enabled: Bool, in system: System = System(),
    completion: @escaping @MainActor (Status, String?) -> Void
  ) {
    if enabled {
      if let previous = system.folderHandler(), previous != system.bundleID {
        system.rememberHandler(previous)
      }
      system.takeFolders { error in
        let refusal = error?.localizedDescription
        Task { @MainActor in
          if let refusal { NSLog("Default file manager: folders not handed over: %@", refusal) }
          system.setFileViewer(system.bundleID)
          let status = status(of: system)
          completion(status, status.isDefault ? nil : refusal)
        }
      }
    } else {
      // Finder declares no folder document type, so the modern API refuses it; the
      // LaunchServices call by bundle identifier accepts it (and any previous handler).
      // Only a role Ocelot holds is given back: where macOS protects the folder type,
      // the call fails although nothing needs restoring.
      var error: String?
      if status(of: system).handlesFolders {
        let previous = system.previousHandler() ?? "com.apple.finder"
        error = system.giveFolders(previous)
      }
      system.setFileViewer(nil)
      completion(status(of: system), error)
    }
  }

  private static func writeFileViewer(_ value: String?) {
    // Lever 2: global NSFileViewer (not sandbox-compatible; silently skipped there).
    CFPreferencesSetValue(
      fileViewerKey, value as CFString?,
      kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    CFPreferencesSynchronize(
      kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
  }

  /// `LSSetDefaultRoleHandlerForContentType` is deprecated since macOS 12 but is the
  /// only call that accepts a handler by bundle identifier (Finder declares no folder
  /// document type, so the modern API refuses it). It is resolved through its symbol so
  /// the build stays warning-free; behavior is identical.
  private typealias SetHandlerFunction = @convention(c) (CFString, UInt32, CFString) -> OSStatus
  /// `RTLD_DEFAULT` is a pointer-cast macro Swift cannot import; this is its value.
  private static let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
  private static let setRoleHandler: SetHandlerFunction? = {
    guard let symbol = dlsym(rtldDefault, "LSSetDefaultRoleHandlerForContentType") else {
      return nil
    }
    return unsafeBitCast(symbol, to: SetHandlerFunction.self)
  }()

  private static func restoreFolderHandler(_ handlerBundleID: String) -> String? {
    guard let setRoleHandler else { return String(localized: "LaunchServices is unavailable.") }
    let allRoles: UInt32 = 0xFFFF_FFFF  // kLSRolesAll
    var firstError: String?
    for type in [UTType.folder.identifier, UTType.directory.identifier] {
      let status = setRoleHandler(type as CFString, allRoles, handlerBundleID as CFString)
      if status != noErr, firstError == nil {
        firstError = String(
          localized:
            "Couldn’t restore the previous folder handler (LaunchServices error \(status)).")
      }
    }
    return firstError
  }
}
