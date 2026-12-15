import AppKit

/// The application object's own properties and elements: AppKit asks the
/// delegate for the keys it says it handles.
extension OpenRequestDelegate {
  private static let scriptKeys: Set<String> = [
    "scriptWindows", "scriptFinderWindows", "scriptDisks", "scriptSelection",
    "scriptInsertionLocation", "scriptHome", "scriptStartupDisk",
  ]

  func application(_ sender: NSApplication, delegateHandlesKey key: String) -> Bool {
    Self.scriptKeys.contains(key)
  }

  // MARK: Windows

  /// `window` and `Finder window` are the same browser windows, frontmost first.
  @MainActor @objc var scriptWindows: [ScriptableWindow] {
    ScriptingContext.windows.map(ScriptableWindow.make)
  }
  @MainActor @objc var scriptFinderWindows: [ScriptableWindow] { scriptWindows }

  @MainActor @objc(valueInScriptWindowsWithUniqueID:)
  func scriptWindow(withUniqueID id: String) -> ScriptableWindow? {
    scriptWindows.first { $0.uniqueID == id }
  }

  @MainActor @objc(valueInScriptFinderWindowsWithUniqueID:)
  func scriptFinderWindow(withUniqueID id: String) -> ScriptableWindow? {
    scriptWindow(withUniqueID: id)
  }

  // MARK: Places

  @MainActor @objc var scriptHome: ScriptableContainer {
    ScriptableItem.folder(StandardLocations.home)
  }
  @MainActor @objc var scriptStartupDisk: ScriptableContainer {
    ScriptableItem.folder(StandardLocations.root)
  }
  @MainActor @objc var scriptInsertionLocation: ScriptableContainer {
    ScriptingContext.insertionLocation
  }

  @MainActor @objc var scriptDisks: [ScriptableContainer] {
    do {
      return try ScriptFileSystem.volumes().map(ScriptableItem.folder)
    } catch {
      NSScriptCommand.current()?.setScriptError(error)
      return []
    }
  }

  @MainActor @objc(valueInScriptDisksWithName:)
  func scriptDisk(named name: String) -> ScriptableContainer? {
    scriptDisks.first { $0.name == name }
  }

  // MARK: Selection

  /// The front window's selection; setting it selects items that window shows.
  @MainActor @objc var scriptSelection: [ScriptableItem] { ScriptingContext.selection }

  @MainActor @objc(setScriptSelection:)
  func setScriptSelection(_ value: Any?) {
    do {
      try ScriptingContext.select(try ScriptValue.fileURLs(value))
    } catch {
      NSScriptCommand.current()?.setScriptError(error)
    }
  }
}
