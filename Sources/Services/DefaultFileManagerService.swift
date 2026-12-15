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
@MainActor
enum DefaultFileManagerService {
  private static let fileViewerKey = "NSFileViewer" as CFString
  private static var bundleID: String { AppIdentity.bundleID }

  struct Status: Equatable {
    var handlesFolders: Bool
    var isFileViewer: Bool
    /// One switch for the user: on when any lever is set, so a half-applied state can be cleared.
    var isDefault: Bool { handlesFolders || isFileViewer }
  }

  static var status: Status {
    let folderHandler = NSWorkspace.shared.urlForApplication(toOpen: .folder)
    let handles = folderHandler.map { Bundle(url: $0)?.bundleIdentifier == bundleID } ?? false
    let viewer =
      CFPreferencesCopyValue(
        fileViewerKey, kCFPreferencesAnyApplication,
        kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? String
    return Status(handlesFolders: handles, isFileViewer: viewer == bundleID)
  }

  private static let previousHandlerKey = "previousFolderHandlerBundleID"

  /// Enable or restore the previous handler. Completion reports the resulting status and any error text.
  static func setDefault(
    _ enabled: Bool, completion: @escaping @MainActor (Status, String?) -> Void
  ) {
    if enabled {
      // Remember who handled folders before us so "off" can restore exactly that.
      let previous = NSWorkspace.shared.urlForApplication(toOpen: .folder).flatMap {
        Bundle(url: $0)?.bundleIdentifier
      }
      if let previous, previous != bundleID {
        UserDefaults.standard.set(previous, forKey: previousHandlerKey)
      }
      NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpen: .folder) {
        error in
        Task { @MainActor in
          setFileViewer(bundleID)
          completion(status, error?.localizedDescription)
        }
      }
    } else {
      // Finder declares no folder document type, so the modern API refuses it; the
      // LaunchServices call by bundle identifier accepts it (and any previous handler).
      let previous = UserDefaults.standard.string(forKey: previousHandlerKey) ?? "com.apple.finder"
      let error = restoreFolderHandler(previous)
      setFileViewer(nil)
      completion(status, error)
    }
  }

  private static func setFileViewer(_ value: String?) {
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
