import AppKit

/// A browser window, frontmost first. Its `target` is the folder of its
/// active tab's active pane. Wrappers are made fresh on every access and
/// identified by the window's id, so a script's reference keeps pointing
/// at the same window. This is the dictionary's "window": AppKit reads an
/// element's properties from the class the element is declared as, so
/// `target of front window` needs them here; every instance is a
/// `ScriptableFinderWindow`, which "Finder window" names.
@MainActor
@objc(OcelotScriptableWindow)
class ScriptableWindow: NSObject {
  let state: WindowState

  /// Wrappers are always Finder windows: `ScriptableWindow.make`.
  fileprivate init(_ state: WindowState) {
    self.state = state
  }

  static func make(_ state: WindowState) -> ScriptableWindow { ScriptableFinderWindow(state) }

  @objc var uniqueID: String { state.id.uuidString }
  @objc var name: String { state.activePane.title }

  /// Nil while the window shows a server, an archive or a list such as Recents.
  @objc var target: ScriptableContainer? { ScriptingContext.folderItem(of: state.activePane) }

  /// `set target of …`: the value comes as the script wrote it (a folder
  /// reference, a file, an alias), so the setter takes anything.
  @objc(setTarget:)
  func setTarget(_ value: Any?) {
    ScriptingContext.setTarget(of: state.activePane, to: value)
  }

  @objc var currentView: FourCharCode {
    get { ScriptView.code(for: state.activePane.viewMode) }
    set {
      guard let mode = ScriptView.mode(for: newValue) else {
        NSScriptCommand.current()?.setScriptError(
          ScriptingContext.Failure.badInput(String(localized: "Unknown view.")))
        return
      }
      state.activePane.setViewMode(mode)
    }
  }

  @objc var scriptTabs: [ScriptableTab] { state.tabs.map { ScriptableTab($0, in: self) } }

  @objc(valueInScriptTabsWithUniqueID:)
  func tab(withUniqueID id: String) -> ScriptableTab? {
    scriptTabs.first { $0.uniqueID == id }
  }

  @objc func handleCloseScriptCommand(_ command: NSCloseCommand) -> Any? {
    state.closeHostWindow?()
    return nil
  }

  /// `NSApp.classDescription` is not the scripting one: ask for the application's by class.
  override var objectSpecifier: NSScriptObjectSpecifier? {
    guard let application = NSScriptClassDescription(for: NSApplication.self) else { return nil }
    return NSUniqueIDSpecifier(
      containerClassDescription: application, containerSpecifier: nil,
      key: "scriptFinderWindows", uniqueID: uniqueID)
  }
}

@MainActor
@objc(OcelotScriptableFinderWindow)
final class ScriptableFinderWindow: ScriptableWindow {}

/// A tab of a browser window: its own `target`, a `name`, `close`.
@MainActor
@objc(OcelotScriptableTab)
final class ScriptableTab: NSObject {
  let tab: TabState
  /// Strong: wrappers are made per access, so the window would be gone
  /// before AppKit asks for this tab's reference (no cycle: windows keep no tabs).
  let window: ScriptableWindow

  init(_ tab: TabState, in window: ScriptableWindow) {
    self.tab = tab
    self.window = window
  }

  @objc var uniqueID: String { tab.id.uuidString }
  @objc var name: String { tab.activePane.title }

  @objc var target: ScriptableContainer? { ScriptingContext.folderItem(of: tab.activePane) }

  @objc(setTarget:)
  func setTarget(_ value: Any?) {
    ScriptingContext.setTarget(of: tab.activePane, to: value)
  }

  @objc func handleCloseScriptCommand(_ command: NSCloseCommand) -> Any? {
    // The last tab closes its window, as ⌘W does.
    if !window.state.close(tab) { window.state.closeHostWindow?() }
    return nil
  }

  override var objectSpecifier: NSScriptObjectSpecifier? {
    guard let container = NSScriptClassDescription(for: type(of: window)) else { return nil }
    return NSUniqueIDSpecifier(
      containerClassDescription: container, containerSpecifier: window.objectSpecifier,
      key: "scriptTabs", uniqueID: uniqueID)
  }
}

/// `current view`: the system file manager's view names and codes. Ocelot
/// has no column view; asking for it gives the list.
enum ScriptView {
  static let iconView = FourCharCode(code: "icnv")
  static let listView = FourCharCode(code: "lsvw")
  static let columnView = FourCharCode(code: "clvw")
  static let flowView = FourCharCode(code: "flvw")

  static func code(for mode: ViewMode) -> FourCharCode {
    switch mode {
    case .list: return listView
    case .gridSmall, .gridMedium, .gridLarge: return iconView
    case .gallery: return flowView
    }
  }

  static func mode(for code: FourCharCode) -> ViewMode? {
    switch code {
    case listView, columnView: return .list
    case iconView: return .gridMedium
    case flowView: return .gallery
    default: return nil
    }
  }

  /// The view's name in an answer to an MCP client.
  static func name(for mode: ViewMode) -> String {
    switch mode {
    case .list: return "list"
    case .gridSmall, .gridMedium, .gridLarge: return "icons"
    case .gallery: return "gallery"
    }
  }
}
