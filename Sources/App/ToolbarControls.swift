import SwiftUI

// The toolbar's controls. A customizable toolbar builds each item once and
// keeps the values it was built with: a control given a pane would watch that
// pane for good, while a tab switch or a restored session makes another pane
// active. So every item holds the window and reads what it shows through
// `window.derived`, computed from the active pane: Observation re-renders the
// item only when that look changes, since each re-render costs AppKit a
// rebuild of the item and a tab switch would otherwise rebuild them all.
// Actions look up the active pane when they run. Every control routes
// through CommandRegistry (dogfooding rule).

/// Hover tooltip = command title plus its menu shortcut ("Back (⌘[)"), both
/// from the same tables the menu bar uses.
@MainActor
func toolbarTooltip(_ id: CommandID, registry: CommandRegistry, pane: PaneModel) -> String {
  let title = registry.title(for: id, pane: pane)
  guard let shortcut = registry.shortcut(for: id) else { return title }
  return String(localized: "\(title) (\(shortcut.display))")
}

/// What a command shows in the toolbar and its menus.
struct ToolbarCommandLook: Equatable {
  var title: String
  var symbol: String
  var enabled: Bool
  var tooltip: String

  /// The short title by default: the label sits in the toolbar ("Undo"); the
  /// tooltip names what it does now ("Undo Move"). `followsPane`: the label
  /// is the pane's title ("Unlock").
  @MainActor
  init(
    _ id: CommandID, registry: CommandRegistry, pane: PaneModel, symbol: String = "",
    followsPane: Bool = false
  ) {
    title = registry.title(for: id, pane: followsPane ? pane : nil)
    self.symbol = symbol
    enabled = registry.isEnabled(id, pane: pane)
    tooltip = toolbarTooltip(id, registry: registry, pane: pane)
  }
}

/// One registry command; greys out exactly as its menu item does. The symbol
/// may follow the window's state (Properties fills while its panel is open).
struct ToolbarCommandButton: View {
  let window: WindowState
  let registry: CommandRegistry
  let id: CommandID
  let followsPane: Bool
  let symbol: @MainActor (WindowState) -> String
  @Environment(\.layoutDirection) private var layoutDirection

  init(window: WindowState, registry: CommandRegistry, id: CommandID, symbol: String) {
    self.init(window: window, registry: registry, id: id) { _ in symbol }
  }

  /// `followsPane`: the label is the pane's title ("Unlock"), not the short one.
  init(
    window: WindowState, registry: CommandRegistry, id: CommandID, followsPane: Bool = false,
    symbol: @escaping @MainActor (WindowState) -> String
  ) {
    self.window = window
    self.registry = registry
    self.id = id
    self.followsPane = followsPane
    self.symbol = symbol
  }

  #if DEBUG
    /// Tests watch what each button last showed (ToolbarItemsTests).
    static var onRender: ((CommandID, Bool) -> Void)?
  #endif

  var body: some View {
    let look = window.derived("toolbar.command.\(id.rawValue)") {
      [registry, id, followsPane, symbol] window in
      ToolbarCommandLook(
        id, registry: registry, pane: window.activePane, symbol: symbol(window),
        followsPane: followsPane)
    }
    #if DEBUG
      let _ = Self.onRender?(id, look.enabled)
    #endif
    Button {
      registry.perform(id, pane: window.activePane)
    } label: {
      Label(look.title, systemImage: DirectionalSymbol.name(look.symbol, in: layoutDirection))
    }
    .disabled(!look.enabled)
    .help(look.tooltip)
  }
}

/// The three view families the toolbar offers; the grid sizes are one choice.
enum ToolbarViewChoice: Hashable {
  case icons, list, gallery

  init(_ mode: ViewMode) {
    switch mode {
    case .gridSmall, .gridMedium, .gridLarge: self = .icons
    case .list: self = .list
    case .gallery: self = .gallery
    }
  }

  var command: CommandID {
    switch self {
    case .icons: return .viewGridMedium
    case .list: return .viewList
    case .gallery: return .viewGallery
    }
  }

  var symbol: String {
    switch self {
    case .icons: return "square.grid.2x2"
    case .list: return "list.bullet"
    case .gallery: return "photo.on.rectangle"
    }
  }

  /// Shows `current`; picking a choice runs its command on the active pane.
  @MainActor
  static func binding(_ current: Self, window: WindowState, registry: CommandRegistry)
    -> Binding<Self>
  {
    Binding(
      get: { current },
      set: { choice in registry.perform(choice.command, pane: window.activePane) })
  }
}

/// What View ▾ and Sort ▾ show of the active pane.
struct ToolbarViewLook: Equatable {
  var choice: ToolbarViewChoice
  var sort: SortSpec
  var includeHidden: Bool

  @MainActor
  init(_ pane: PaneModel) {
    choice = ToolbarViewChoice(pane.viewMode)
    sort = pane.sortSpec
    includeHidden = pane.includeHidden
  }
}

/// View ▾: view modes, Sort By ▸ and hidden files in one menu.
struct ToolbarViewMenu: View {
  let window: WindowState
  let registry: CommandRegistry

  var body: some View {
    let look = window.derived("toolbar.viewMenu") { ToolbarViewLook($0.activePane) }
    let perform = { [window, registry] (id: CommandID) in
      registry.perform(id, pane: window.activePane)
    }
    Menu {
      Picker(
        "View",
        selection: ToolbarViewChoice.binding(look.choice, window: window, registry: registry)
      ) {
        Text(registry.title(for: .viewGridMedium)).tag(ToolbarViewChoice.icons)
        Text(registry.title(for: .viewList)).tag(ToolbarViewChoice.list)
        Text(registry.title(for: .viewGallery)).tag(ToolbarViewChoice.gallery)
      }
      .pickerStyle(.inline)
      Divider()
      Menu("Sort By") { ToolbarSortItems(spec: look.sort, registry: registry, perform: perform) }
      Divider()
      Toggle(
        isOn: Binding(get: { look.includeHidden }, set: { _ in perform(.toggleHidden) })
      ) {
        Text(registry.title(for: .toggleHidden))
      }
    } label: {
      Label("View", systemImage: look.choice.symbol)
    }
    .help("View and sorting")
  }
}

/// The view modes as one segmented control. One toolbar item, so Icon and
/// Text keeps the three together under one label ("View"); a group of
/// buttons would split into three items, each with its menu title.
struct ToolbarViewSwitcher: View {
  let window: WindowState
  let registry: CommandRegistry

  private struct Look: Equatable {
    var choice: ToolbarViewChoice
    /// Grouped search results are one list of their own: no mode shows there.
    var isEnabled: Bool
    var tooltips: [ToolbarViewChoice: String]
  }

  private static let choices: [ToolbarViewChoice] = [.icons, .list, .gallery]

  var body: some View {
    let look = window.derived("toolbar.viewSwitcher") { [registry] window in
      let pane = window.activePane
      return Look(
        choice: ToolbarViewChoice(pane.viewMode),
        isEnabled: !pane.showsGroupedResults,
        tooltips: Dictionary(
          uniqueKeysWithValues: Self.choices.map { choice in
            (choice, toolbarTooltip(choice.command, registry: registry, pane: pane))
          }))
    }
    Picker(
      "View", selection: ToolbarViewChoice.binding(look.choice, window: window, registry: registry)
    ) {
      ForEach(Self.choices, id: \.self) { choice in
        Image(systemName: choice.symbol).tag(choice)
          .help(look.tooltips[choice] ?? "")
      }
    }
    .pickerStyle(.segmented)
    .disabled(!look.isEnabled)
    .help("View")
  }
}

/// A module's mode switcher (ToolbarChoiceOffer): one segment per command,
/// the checked one selected; picking a segment runs its command.
struct ToolbarChoiceSwitcher: View {
  let window: WindowState
  let registry: CommandRegistry
  let offer: ToolbarChoiceOffer

  private struct Look: Equatable {
    var checked: CommandID?
    var enabled: Bool
    var tooltips: [CommandID: String]
  }

  var body: some View {
    let look = window.derived("toolbar.choice.\(offer.id)") { [registry, offer] window in
      let pane = window.activePane
      return Look(
        checked: offer.choices.first { registry.isChecked($0.id, pane: pane) == true }?.id,
        enabled: offer.choices.contains { registry.isEnabled($0.id, pane: pane) },
        tooltips: Dictionary(
          offer.choices.map { ($0.id, toolbarTooltip($0.id, registry: registry, pane: pane)) },
          uniquingKeysWith: { first, _ in first }))
    }
    let selection = Binding<CommandID?>(
      get: { look.checked },
      set: { [window, registry] picked in
        guard let picked, picked != look.checked else { return }
        registry.perform(picked, pane: window.activePane)
      })
    Picker(selection: selection) {
      ForEach(offer.choices) { choice in
        Image(systemName: choice.symbol).tag(Optional(choice.id))
          .help(look.tooltips[choice.id] ?? "")
      }
    } label: {
      Text(offer.title)
    }
    .pickerStyle(.segmented)
    .disabled(!look.enabled)
  }
}

/// Sort ▾, beside the view switcher.
struct ToolbarSortMenu: View {
  let window: WindowState
  let registry: CommandRegistry

  var body: some View {
    let spec = window.derived("toolbar.sort") { $0.activePane.sortSpec }
    Menu {
      ToolbarSortItems(spec: spec, registry: registry) { [window, registry] id in
        registry.perform(id, pane: window.activePane)
      }
    } label: {
      Label("Sort", systemImage: "arrow.up.arrow.down")
    }
    .help("Sort by name, size, date or kind")
  }
}

/// Sort By choices, shared by View ▾ and Sort ▾.
struct ToolbarSortItems: View {
  let spec: SortSpec
  let registry: CommandRegistry
  let perform: (CommandID) -> Void

  private var field: Binding<SortField> {
    Binding(
      get: { spec.field },
      set: { field in
        guard field != spec.field else { return }
        switch field {
        case .name: perform(.sortByName)
        case .size: perform(.sortBySize)
        case .dateModified: perform(.sortByDate)
        case .kind: perform(.sortByKind)
        case .tags, .dateCreated, .dateAdded, .dateAccessed, .owner:
          break  // not offered here: only these columns' headers sort by them
        }
      })
  }

  var body: some View {
    Picker("Sort By", selection: field) {
      Text(registry.title(for: .sortByName)).tag(SortField.name)
      Text(registry.title(for: .sortBySize)).tag(SortField.size)
      Text(registry.title(for: .sortByDate)).tag(SortField.dateModified)
      Text(registry.title(for: .sortByKind)).tag(SortField.kind)
    }
    .pickerStyle(.inline)
    Divider()
    Toggle(
      isOn: Binding(get: { !spec.ascending }, set: { _ in perform(.sortReverse) })
    ) {
      Text(registry.title(for: .sortReverse))
    }
    Toggle(
      isOn: Binding(get: { spec.dirsFirst }, set: { _ in perform(.sortFoldersFirst) })
    ) {
      Text(registry.title(for: .sortFoldersFirst))
    }
  }
}

/// New ▾: a click makes a folder; the menu has the document kinds and templates.
struct ToolbarNewMenu: View {
  let window: WindowState
  let registry: CommandRegistry

  var body: some View {
    let look = window.derived("toolbar.newMenu") { [registry] window in
      ToolbarCommandLook(.newFolder, registry: registry, pane: window.activePane)
    }
    Menu {
      ToolbarNewMenuItems(window: window, registry: registry)
    } label: {
      // Not New Folder's symbol: the palette offers both.
      Label("New", systemImage: "doc.badge.plus")
    } primaryAction: {
      registry.perform(.newFolder, pane: window.activePane)
    }
    .disabled(!look.enabled)
    .help(look.tooltip)
  }
}

/// New ▾'s menu: built from the pane it is opened on, in a view of its own
/// so the toolbar item itself does not follow the pane.
private struct ToolbarNewMenuItems: View {
  let window: WindowState
  let registry: CommandRegistry

  var body: some View {
    let model = window.activePane
    ToolbarMenuItem(model: model, registry: registry, id: .newFolder)
    Divider()
    NewDocumentItems(menu: NewDocumentMenu(registry: registry, pane: model))
  }
}

/// Paste ▾: a click pastes; the menu adds Paste Alias and Paste Symbolic Link.
struct ToolbarPasteMenu: View {
  let window: WindowState
  let registry: CommandRegistry

  private struct Look: Equatable {
    var paste: ToolbarCommandLook
    var alias: ToolbarCommandLook
    var symbolicLink: ToolbarCommandLook
  }

  var body: some View {
    let look = window.derived("toolbar.pasteMenu") { [registry] window in
      let pane = window.activePane
      return Look(
        paste: ToolbarCommandLook(.paste, registry: registry, pane: pane),
        alias: ToolbarCommandLook(.pasteAlias, registry: registry, pane: pane),
        symbolicLink: ToolbarCommandLook(.pasteSymbolicLink, registry: registry, pane: pane))
    }
    Menu {
      item(.paste, look.paste)
      item(.pasteAlias, look.alias)
      item(.pasteSymbolicLink, look.symbolicLink)
    } label: {
      // Not Paste's symbol: the menu is what sets it apart.
      Label(registry.title(for: .paste), systemImage: "list.bullet.clipboard")
    } primaryAction: {
      registry.perform(.paste, pane: window.activePane)
    }
    .disabled(!look.paste.enabled)
    .help(look.paste.tooltip)
  }

  private func item(_ id: CommandID, _ look: ToolbarCommandLook) -> some View {
    Button(look.title) { registry.perform(id, pane: window.activePane) }
      .disabled(!look.enabled)
  }
}

/// A registry command inside one of the toolbar's menus.
struct ToolbarMenuItem: View {
  let model: PaneModel
  let registry: CommandRegistry
  let id: CommandID

  var body: some View {
    Button(registry.title(for: id, pane: model)) { registry.perform(id, pane: model) }
      .disabled(!registry.isEnabled(id, pane: model))
  }
}

/// Cut, Copy and Paste in one group. A ControlGroup reaches AppKit as a native
/// NSToolbarItemGroup in its automatic representation: separate buttons while
/// the toolbar has room, one pull-down when it has not.
struct ToolbarClipboardGroup: View {
  let window: WindowState
  let registry: CommandRegistry

  static let cutSymbol = "scissors"
  static let copySymbol = "doc.on.doc"
  static let pasteSymbol = "doc.on.clipboard"

  var body: some View {
    ControlGroup {
      ToolbarCommandButton(window: window, registry: registry, id: .cut, symbol: Self.cutSymbol)
      ToolbarCommandButton(window: window, registry: registry, id: .copy, symbol: Self.copySymbol)
      ToolbarCommandButton(
        window: window, registry: registry, id: .paste, symbol: Self.pasteSymbol)
    } label: {
      Label("Clipboard", systemImage: Self.pasteSymbol)
    }
  }
}
