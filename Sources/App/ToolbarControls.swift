import SwiftUI

// The toolbar's controls. A customizable toolbar builds each item once and
// keeps the values it was built with: a control given a pane would watch that
// pane for good, while a tab switch or a restored session makes another pane
// active. So every item's root view holds the window, looks up the active
// pane in its own body, and Observation re-renders it when that pane, its
// selection or its view changes. Views built inside those bodies (menu items,
// Sort By) may take the pane: they are rebuilt with their parent. Every
// control routes through CommandRegistry (dogfooding rule).

/// Hover tooltip = command title plus its menu shortcut ("Back (⌘[)"), both
/// from the same tables the menu bar uses.
@MainActor
func toolbarTooltip(_ id: CommandID, registry: CommandRegistry, pane: PaneModel) -> String {
  let title = registry.title(for: id, pane: pane)
  guard let shortcut = registry.shortcut(for: id) else { return title }
  return String(localized: "\(title) (\(shortcut.display))")
}

/// One registry command; greys out exactly as its menu item does. The symbol
/// may follow the window's state (Properties fills while its panel is open).
struct ToolbarCommandButton: View {
  let window: WindowState
  let registry: CommandRegistry
  let id: CommandID
  /// The label is the pane's title ("Unlock"), not the short one.
  let followsPane: Bool
  let symbol: (WindowState) -> String
  @Environment(\.layoutDirection) private var layoutDirection

  init(window: WindowState, registry: CommandRegistry, id: CommandID, symbol: String) {
    self.init(window: window, registry: registry, id: id) { _ in symbol }
  }

  init(
    window: WindowState, registry: CommandRegistry, id: CommandID, followsPane: Bool = false,
    symbol: @escaping (WindowState) -> String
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
    let model = window.activePane
    let enabled = registry.isEnabled(id, pane: model)
    #if DEBUG
      let _ = Self.onRender?(id, enabled)
    #endif
    Button {
      registry.perform(id, pane: model)
    } label: {
      // The short title by default: the label sits in the toolbar ("Undo");
      // the tooltip names what it does now ("Undo Move").
      Label(
        registry.title(for: id, pane: followsPane ? model : nil),
        systemImage: DirectionalSymbol.name(symbol(window), in: layoutDirection))
    }
    .disabled(!enabled)
    .help(toolbarTooltip(id, registry: registry, pane: model))
  }
}

/// The three view families the toolbar offers; the grid sizes are one choice.
enum ToolbarViewChoice: Hashable {
  case icons, list, gallery

  @MainActor
  static func binding(_ model: PaneModel, _ registry: CommandRegistry) -> Binding<Self> {
    Binding(
      get: {
        switch model.viewMode {
        case .gridSmall, .gridMedium, .gridLarge: return .icons
        case .list: return .list
        case .gallery: return .gallery
        }
      },
      set: { choice in
        switch choice {
        case .icons: registry.perform(.viewGridMedium, pane: model)
        case .list: registry.perform(.viewList, pane: model)
        case .gallery: registry.perform(.viewGallery, pane: model)
        }
      })
  }

  var symbol: String {
    switch self {
    case .icons: return "square.grid.2x2"
    case .list: return "list.bullet"
    case .gallery: return "photo.on.rectangle"
    }
  }
}

/// View ▾: view modes, Sort By ▸ and hidden files in one menu.
struct ToolbarViewMenu: View {
  let window: WindowState
  let registry: CommandRegistry

  var body: some View {
    let model = window.activePane
    let choice = ToolbarViewChoice.binding(model, registry)
    Menu {
      Picker("View", selection: choice) {
        Text(registry.title(for: .viewGridMedium)).tag(ToolbarViewChoice.icons)
        Text(registry.title(for: .viewList)).tag(ToolbarViewChoice.list)
        Text(registry.title(for: .viewGallery)).tag(ToolbarViewChoice.gallery)
      }
      .pickerStyle(.inline)
      Divider()
      Menu("Sort By") { ToolbarSortItems(model: model, registry: registry) }
      Divider()
      Toggle(
        isOn: Binding(
          get: { model.includeHidden },
          set: { _ in registry.perform(.toggleHidden, pane: model) })
      ) {
        Text(registry.title(for: .toggleHidden))
      }
    } label: {
      Label("View", systemImage: choice.wrappedValue.symbol)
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

  var body: some View {
    let model = window.activePane
    Picker("View", selection: ToolbarViewChoice.binding(model, registry)) {
      Image(systemName: ToolbarViewChoice.icons.symbol).tag(ToolbarViewChoice.icons)
        .help(toolbarTooltip(.viewGridMedium, registry: registry, pane: model))
      Image(systemName: ToolbarViewChoice.list.symbol).tag(ToolbarViewChoice.list)
        .help(toolbarTooltip(.viewList, registry: registry, pane: model))
      Image(systemName: ToolbarViewChoice.gallery.symbol).tag(ToolbarViewChoice.gallery)
        .help(toolbarTooltip(.viewGallery, registry: registry, pane: model))
    }
    .pickerStyle(.segmented)
    .help("View")
  }
}

/// A module's mode switcher (ToolbarChoiceOffer): one segment per command,
/// the checked one selected; picking a segment runs its command.
struct ToolbarChoiceSwitcher: View {
  let window: WindowState
  let registry: CommandRegistry
  let offer: ToolbarChoiceOffer

  var body: some View {
    let model = window.activePane
    let selection = Binding<CommandID?>(
      get: { offer.choices.first { registry.isChecked($0.id, pane: model) == true }?.id },
      set: { picked in
        guard let picked, registry.isChecked(picked, pane: model) != true else { return }
        registry.perform(picked, pane: model)
      })
    Picker(selection: selection) {
      ForEach(offer.choices) { choice in
        Image(systemName: choice.symbol).tag(Optional(choice.id))
          .help(toolbarTooltip(choice.id, registry: registry, pane: model))
      }
    } label: {
      Text(offer.title)
    }
    .pickerStyle(.segmented)
    .disabled(!offer.choices.contains { registry.isEnabled($0.id, pane: model) })
  }
}

/// Sort ▾, beside the view switcher.
struct ToolbarSortMenu: View {
  let window: WindowState
  let registry: CommandRegistry

  var body: some View {
    let model = window.activePane
    Menu {
      ToolbarSortItems(model: model, registry: registry)
    } label: {
      Label("Sort", systemImage: "arrow.up.arrow.down")
    }
    .help("Sort by name, size, date or kind")
  }
}

/// Sort By choices, shared by View ▾ and Sort ▾.
struct ToolbarSortItems: View {
  let model: PaneModel
  let registry: CommandRegistry

  private var field: Binding<SortField> {
    Binding(
      get: { model.sortSpec.field },
      set: { field in
        guard field != model.sortSpec.field else { return }
        switch field {
        case .name: registry.perform(.sortByName, pane: model)
        case .size: registry.perform(.sortBySize, pane: model)
        case .dateModified: registry.perform(.sortByDate, pane: model)
        case .kind: registry.perform(.sortByKind, pane: model)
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
      isOn: Binding(
        get: { !model.sortSpec.ascending },
        set: { _ in registry.perform(.sortReverse, pane: model) })
    ) {
      Text(registry.title(for: .sortReverse))
    }
    Toggle(
      isOn: Binding(
        get: { model.sortSpec.dirsFirst },
        set: { _ in registry.perform(.sortFoldersFirst, pane: model) })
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
    let model = window.activePane
    Menu {
      ToolbarMenuItem(model: model, registry: registry, id: .newFolder)
      Divider()
      NewDocumentItems(menu: NewDocumentMenu(registry: registry, pane: model))
    } label: {
      // Not New Folder's symbol: the palette offers both.
      Label("New", systemImage: "doc.badge.plus")
    } primaryAction: {
      registry.perform(.newFolder, pane: model)
    }
    .disabled(!registry.isEnabled(.newFolder, pane: model))
    .help(toolbarTooltip(.newFolder, registry: registry, pane: model))
  }
}

/// Paste ▾: a click pastes; the menu adds Paste Alias and Paste Symbolic Link.
struct ToolbarPasteMenu: View {
  let window: WindowState
  let registry: CommandRegistry

  var body: some View {
    let model = window.activePane
    Menu {
      ToolbarMenuItem(model: model, registry: registry, id: .paste)
      ToolbarMenuItem(model: model, registry: registry, id: .pasteAlias)
      ToolbarMenuItem(model: model, registry: registry, id: .pasteSymbolicLink)
    } label: {
      // Not Paste's symbol: the menu is what sets it apart.
      Label(registry.title(for: .paste), systemImage: "list.bullet.clipboard")
    } primaryAction: {
      registry.perform(.paste, pane: model)
    }
    .disabled(!registry.isEnabled(.paste, pane: model))
    .help(toolbarTooltip(.paste, registry: registry, pane: model))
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
