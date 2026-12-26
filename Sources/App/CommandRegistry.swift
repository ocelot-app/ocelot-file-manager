import Foundation
import Observation

/// Every user-visible action is registered here. Menus and context menus
/// render from the registry; plugin commands join them.
/// Enabled-state = declarative `AvailabilityRule` evaluated by the host, plus an
/// optional host-only predicate for navigation state (canGoBack etc.) that
/// built-ins need and plugins cannot have.
@MainActor
@Observable
final class CommandRegistry {
  typealias Handler = (CommandContext, PaneModel) -> Void
  /// A question about a pane: whether a command can run there now.
  typealias PanePredicate = (PaneModel) -> Bool
  /// Whether a command applies to `items` in this pane. The items are the
  /// subject of the menu being built: a right-click in the icon view, the
  /// gallery or search results is about the item under the pointer, which
  /// need not be the pane's selection, so a predicate never reads it there.
  typealias SelectionPredicate = (PaneModel, [FileItem]) -> Bool
  /// A title that follows the subject ("Rename 3 Items…", "Unlock").
  typealias TitleProvider = (PaneModel, [FileItem]) -> String

  struct Registered {
    let descriptor: CommandDescriptor
    /// Whether the command applies here at all (see `isApplicable`); nil → always.
    let applicable: SelectionPredicate?
    let enabled: PanePredicate?
    /// A title that depends on the pane ("Lock" / "Unlock"); nil → the descriptor's.
    let title: TitleProvider?
    let execute: Handler
  }

  private(set) var commands: [CommandID: Registered] = [:]
  private(set) var orderedIDs: [CommandID] = []
  /// Commands contributed by plugins (re-registered whenever the catalog changes).
  private(set) var pluginCommandIDs: [CommandID] = []
  /// Where module (Pro) commands appear beyond the context menus, per menu in
  /// listing order (CommandRegistry+ModuleMenus). The core names none of
  /// them; a menu without entries shows nothing for them.
  private(set) var moduleMenuEntries: [ModuleMenu: [ModuleMenuEntry]] = [:]
  /// Module commands offered in Customize Toolbar's palette, in offer order.
  private(set) var toolbarOffers: [ToolbarOffer] = []
  /// Module mode switchers for the palette (`offerChoiceOnToolbar`).
  private(set) var toolbarChoiceOffers: [ToolbarChoiceOffer] = []
  /// Shortcuts of module commands; built-ins keep theirs in `BuiltinShortcut.table`.
  private(set) var moduleShortcuts: [CommandID: BuiltinShortcut] = [:]
  /// Module commands shown with a checkmark (the tab's layout, a strip that is shown).
  private(set) var checkmarks: [CommandID: (PaneModel) -> Bool] = [:]
  /// Commands that need no pane: the app menu works with every window closed.
  private(set) var appActions: [CommandID: () -> Void] = [:]
  /// What context-menu commands do on a sidebar row (CommandRegistry+Tree).
  private(set) var treeCommands: [CommandID: TreeCommand] = [:]

  func setTreeCommand(_ id: CommandID, _ command: TreeCommand) { treeCommands[id] = command }

  /// Shows a registered command in `menu`. A shortcut that a built-in or
  /// another module command already uses is dropped (the command stays):
  /// with two menu items on one key, the menu bar fires whichever it finds first.
  /// Commands listed with the same `group`, one after another, stay together;
  /// a group with a `submenu` title is shown as that submenu.
  func list(
    _ id: CommandID, in menu: ModuleMenu, group: String = "", submenu: String? = nil,
    shortcut: BuiltinShortcut? = nil
  ) {
    let listed = moduleMenuEntries[menu, default: []]
    guard commands[id] != nil, !listed.contains(where: { $0.id == id }) else { return }
    moduleMenuEntries[menu, default: []].append(
      ModuleMenuEntry(id: id, group: group, submenu: submenu))
    guard let shortcut else { return }
    let taken =
      Array(BuiltinShortcut.table.values) + BuiltinShortcut.reserved + Array(moduleShortcuts.values)
    if !taken.contains(where: { $0.sameKeys(as: shortcut) }) { moduleShortcuts[id] = shortcut }
  }

  /// Offers a registered command as a toolbar button in Customize Toolbar's
  /// palette; it is never on the toolbar until the user drags it there.
  func offerOnToolbar(_ id: CommandID, symbol: String, checkedSymbol: String? = nil) {
    guard commands[id] != nil, !isOfferedOnToolbar(id) else { return }
    toolbarOffers.append(ToolbarOffer(id: id, symbol: symbol, checkedSymbol: checkedSymbol))
  }

  /// Offers commands that pick one mode as one segmented control in the
  /// palette. Every choice must be registered and have a checkmark (it marks
  /// the selected segment), and no command may be offered twice.
  func offerChoiceOnToolbar(
    _ id: String, title: LocalizedStringResource, choices: [ToolbarOffer]
  ) {
    let ids = choices.map(\.id)
    guard choices.count > 1, Set(ids).count == ids.count,
      ids.allSatisfy({ commands[$0] != nil && checkmarks[$0] != nil && !isOfferedOnToolbar($0) }),
      !toolbarChoiceOffers.contains(where: { $0.id == id })
    else { return }
    toolbarChoiceOffers.append(ToolbarChoiceOffer(id: id, title: title, choices: choices))
  }

  private func isOfferedOnToolbar(_ id: CommandID) -> Bool {
    toolbarOffers.contains { $0.id == id }
      || toolbarChoiceOffers.contains { $0.choices.contains { $0.id == id } }
  }

  /// The command's menu item carries a checkmark while `isOn` says so.
  func setCheckmark(_ id: CommandID, isOn: @escaping (PaneModel) -> Bool) {
    checkmarks[id] = isOn
  }

  /// The key a command's menu item answers to, if any.
  func shortcut(for id: CommandID) -> BuiltinShortcut? {
    BuiltinShortcut.of(id) ?? moduleShortcuts[id]
  }

  var pluginCommands: [CommandDescriptor] {
    pluginCommandIDs.compactMap { commands[$0]?.descriptor }
  }

  /// Plugin context-menu commands that run without a selection
  /// (`minSelection: 0`), for the empty-area menu; one that needs a selection
  /// could only show there disabled.
  var backgroundPluginCommands: [CommandDescriptor] {
    pluginCommands.filter { $0.placement == .contextMenu && $0.availability.minSelection == 0 }
  }

  func unregister(_ id: CommandID) {
    commands[id] = nil
    orderedIDs.removeAll { $0 == id }
  }

  /// Replaces all plugin commands with the catalog's active ones, each under its
  /// qualified id (`plugin:<plugin>/<command>`): a plugin command can never
  /// shadow a built-in or another plugin's command, and dispatch reaches the
  /// owner by that id alone.
  func registerPluginCommands(from catalog: PluginCatalog) {
    pluginCommandIDs.forEach(unregister)
    pluginCommandIDs = []
    for entry in catalog.activeCommands {
      let descriptor = entry.descriptor
      guard commands[descriptor.id] == nil else {
        catalog.append(
          log: "command \(entry.declared.id.rawValue) is declared twice; the second is skipped",
          to: entry.plugin.id)
        continue
      }
      let id = descriptor.id
      register(descriptor) { context, _ in
        Task { @MainActor in await catalog.execute(id, context: context) }
      }
      pluginCommandIDs.append(id)
    }
  }

  /// `applicable` says whether the command applies to the selection in this
  /// place at all; `enabled` adds the passing states it must wait out.
  func register(
    _ descriptor: CommandDescriptor,
    applicable: SelectionPredicate? = nil,
    enabled: PanePredicate? = nil,
    title: TitleProvider? = nil,
    execute: @escaping Handler
  ) {
    if commands[descriptor.id] == nil { orderedIDs.append(descriptor.id) }
    commands[descriptor.id] = Registered(
      descriptor: descriptor, applicable: applicable, enabled: enabled, title: title,
      execute: execute)
  }

  /// A command of the app itself, always enabled and runnable without a pane.
  func registerAppAction(_ descriptor: CommandDescriptor, action: @escaping () -> Void) {
    register(descriptor) { _, _ in action() }
    appActions[descriptor.id] = action
  }

  func performAppAction(_ id: CommandID) { appActions[id]?() }

  func descriptor(for id: CommandID) -> CommandDescriptor? { commands[id]?.descriptor }

  /// The menu title; with a pane, commands whose wording follows the
  /// subject answer for it (`selection`, else the pane's selection).
  func title(for id: CommandID, pane: PaneModel? = nil, selection: [FileItem]? = nil) -> String {
    guard let command = commands[id] else { return id.rawValue }
    if let pane, let dynamic = command.title {
      return dynamic(pane, selection ?? pane.selectedItems)
    }
    return command.descriptor.title
  }

  func isEnabled(
    _ id: CommandID, pane: PaneModel?, selection: [FileItem]? = nil,
    surface: CommandSurface = .selection
  ) -> Bool {
    guard let pane, let command = commands[id],
      isApplicable(id, pane: pane, selection: selection, surface: surface)
    else { return false }
    return command.enabled?(pane) ?? true
  }

  /// `isEnabled` for a menu-bar item. A disabled item is what keeps its
  /// shortcut from firing, so commands whose keys a search field needs wait
  /// here; context menus and toolbar buttons have no keys and do not.
  func isEnabledInMenuBar(_ id: CommandID, pane: PaneModel?) -> Bool {
    if pane?.isEditingSearch == true, BuiltinShortcut.heldWhileSearching.contains(id) {
      return false
    }
    return isEnabled(id, pane: pane)
  }

  /// Whether the command applies to the selection in this place at all:
  /// Extract to a text file, Rename to three items or Delete to an archive
  /// entry does not. Context menus leave such a command out and only dim one
  /// that applies but must wait (an operation running, a name being edited),
  /// so a passing state never moves the items the user reaches for.
  /// Menu-bar menus keep every item and dim it instead.
  func isApplicable(
    _ id: CommandID, pane: PaneModel?, selection: [FileItem]? = nil,
    surface: CommandSurface = .selection
  ) -> Bool {
    guard let pane, let command = commands[id] else { return false }
    // Plugins receive paths; inside an archive or on a server those are not on
    // disk. A plugin may opt in by listing the scheme in its availability rule.
    if pluginCommandIDs.contains(id), !pane.currentURL.isFileURL,
      let scheme = pane.currentURL.scheme,
      !(command.descriptor.availability.schemes?.contains(scheme) ?? false)
    {
      return false
    }
    // A tab menu's subject is the tab's folder: the pane's selection is not part of it.
    let selected = surface == .tab ? [] : (selection ?? pane.selectedItems)
    guard
      command.descriptor.availability.allows(
        selection: selected,
        directoryWritable: pane.directoryWritable)
    else { return false }
    return command.applicable?(pane, selected) ?? true
  }

  /// Context-menu commands of one section, in registration order.
  func contextCommands(in section: CommandSection) -> [CommandDescriptor] {
    commands(placement: .contextMenu, in: section)
  }

  /// The section's context-menu commands that apply to `selection` here.
  func contextCommands(
    in section: CommandSection, pane: PaneModel, selection: [FileItem]
  ) -> [CommandDescriptor] {
    contextCommands(in: section).filter { isApplicable($0.id, pane: pane, selection: selection) }
  }

  /// Commands of one surface and section, in registration order — every menu
  /// surface (selection context menu, tab menu, …) renders through this.
  func commands(placement: CommandPlacement, in section: CommandSection) -> [CommandDescriptor] {
    orderedIDs.compactMap { commands[$0]?.descriptor }
      .filter { $0.placement == placement && $0.section == section }
  }

  func perform(_ id: CommandID, pane: PaneModel?, surface: CommandSurface = .selection) {
    guard let pane, let command = commands[id], isEnabled(id, pane: pane, surface: surface) else {
      return
    }
    command.execute(context(for: pane, surface: surface), pane)
  }

  func context(for pane: PaneModel, surface: CommandSurface = .selection) -> CommandContext {
    CommandContext(
      selectionPaths: surface == .tab ? [] : pane.selectedItems.map(\.url.path),
      directoryPath: pane.currentURL.path,
      paneID: pane.id.uuidString,
      surface: surface)
  }
}

/// Built-in command identifiers. String form is stable (plugins may reference them later).
extension CommandID {
  static let goBack = CommandID("ocelot.go.back")
  static let goForward = CommandID("ocelot.go.forward")
  static let goUp = CommandID("ocelot.go.up")
  static let reload = CommandID("ocelot.view.reload")
  static let viewGridSmall = CommandID("ocelot.view.gridSmall")
  static let viewGridMedium = CommandID("ocelot.view.gridMedium")
  static let viewGridLarge = CommandID("ocelot.view.gridLarge")
  static let viewList = CommandID("ocelot.view.list")
  static let viewGallery = CommandID("ocelot.view.gallery")
  static let zoomIn = CommandID("ocelot.view.zoomIn")
  static let zoomOut = CommandID("ocelot.view.zoomOut")
  static let zoomReset = CommandID("ocelot.view.zoomReset")
  static let toggleHidden = CommandID("ocelot.view.toggleHidden")
  static let editPath = CommandID("ocelot.go.editPath")
  static let toggleSidebar = CommandID("ocelot.view.toggleSidebar")
  static let rename = CommandID("ocelot.file.rename")
  static let newFolder = CommandID("ocelot.file.newFolder")
  static let moveToTrash = CommandID("ocelot.file.moveToTrash")
  static let deletePermanently = CommandID("ocelot.file.deletePermanently")
  static let quickLook = CommandID("ocelot.file.quickLook")
  static let undo = CommandID("ocelot.edit.undo")
  static let redo = CommandID("ocelot.edit.redo")
  static let cut = CommandID("ocelot.edit.cut")
  static let copy = CommandID("ocelot.edit.copy")
  static let paste = CommandID("ocelot.edit.paste")
  static let selectAll = CommandID("ocelot.edit.selectAll")
  static let newTab = CommandID("ocelot.tab.new")
  static let closeTab = CommandID("ocelot.tab.close")
  static let closeWindow = CommandID("ocelot.window.close")
  static let nextTab = CommandID("ocelot.tab.next")
  // Tab context menu (placement .tabMenu; plugins may contribute there too)
  static let duplicateTab = CommandID("ocelot.tab.duplicate")
  static let moveTabToNewWindow = CommandID("ocelot.tab.moveToNewWindow")
  static let editTabPath = CommandID("ocelot.tab.editPath")
  static let copyTabPath = CommandID("ocelot.tab.copyPath")
  static let closeOtherTabs = CommandID("ocelot.tab.closeOthers")
  static let closeTabsLeft = CommandID("ocelot.tab.closeLeft")
  static let closeTabsRight = CommandID("ocelot.tab.closeRight")
  static let previousTab = CommandID("ocelot.tab.previous")
  static let find = CommandID("ocelot.search.find")
  static let open = CommandID("ocelot.file.open")
  static let openInNewWindow = CommandID("ocelot.file.openInNewWindow")
  static let openInNewTab = CommandID("ocelot.file.openInNewTab")
  static let showInFinder = CommandID("ocelot.file.showInFinder")
  static let compress = CommandID("ocelot.file.compress")
  static let addToFavorites = CommandID("ocelot.file.addToFavorites")
  static let duplicate = CommandID("ocelot.file.duplicate")
  static let getInfo = CommandID("ocelot.file.getInfo")
  static let sortByName = CommandID("ocelot.sort.name")
  static let sortBySize = CommandID("ocelot.sort.size")
  static let sortByDate = CommandID("ocelot.sort.date")
  static let sortByKind = CommandID("ocelot.sort.kind")
  static let sortReverse = CommandID("ocelot.sort.reverse")
  static let sortFoldersFirst = CommandID("ocelot.sort.foldersFirst")
  static let extractHere = CommandID("ocelot.file.extractHere")
  static let extractTo = CommandID("ocelot.file.extractTo")
  static let connectToServer = CommandID("ocelot.go.connectToServer")
  static let showOriginal = CommandID("ocelot.file.showOriginal")
  static let makeAlias = CommandID("ocelot.file.makeAlias")
  static let editLinkTarget = CommandID("ocelot.file.editLinkTarget")
  static let pasteAlias = CommandID("ocelot.edit.pasteAlias")
  static let pasteSymbolicLink = CommandID("ocelot.edit.pasteSymbolicLink")
  static let toggleLock = CommandID("ocelot.file.toggleLock")
}
