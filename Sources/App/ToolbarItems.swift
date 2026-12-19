import SwiftUI

/// Customizable toolbar (View ▸ Customize Toolbar…, or the toolbar's context
/// menu). Navigation sits at the leading edge; everything else is aligned to
/// the trailing edge: New Folder, the Cut/Copy/Paste group, Delete, the
/// view switcher, Sort ▾ and Properties by default. The Cut/Copy/Paste
/// group is a native toolbar item group that folds into one pull-down when
/// the toolbar runs out of room. View ▾, New ▾, Paste ▾ and the other
/// built-ins wait in the customization palette. One control per job: the
/// palette offers no second view switcher and no single Cut, Copy or Paste.
/// A toggle fills its symbol while it is on, as Properties does. Plugins get no toolbar
/// buttons. The controls themselves are in ToolbarControls.swift.
struct BrowserToolbarItems: CustomizableToolbarContent {
  /// The window, never a pane: see ToolbarControls.swift.
  let window: WindowState
  let registry: CommandRegistry

  /// A registry command offered as a toolbar button, with its SF Symbol.
  struct CommandButton: Identifiable {
    let id: CommandID
    let symbol: String
    /// A toggle shows `onSymbol` while `isOn` holds for the active pane.
    var onSymbol: String? = nil
    var isOn: KeyPath<PaneModel, Bool>? = nil
    /// The label follows the pane ("Lock" / "Unlock"); otherwise the short
    /// title, since a long one ("Undo Move 3 Items") would resize the item.
    var followsPane = false

    @MainActor
    func symbol(for pane: PaneModel) -> String {
      guard let onSymbol, let isOn, pane[keyPath: isOn] else { return symbol }
      return onSymbol
    }
  }

  /// Hidden by default: in the customization palette, in this order.
  static let paletteCommands: [CommandButton] = [
    CommandButton(id: .rename, symbol: "pencil"),
    CommandButton(id: .duplicate, symbol: "plus.square.on.square"),
    CommandButton(id: .compress, symbol: "archivebox"),
    CommandButton(id: .quickLook, symbol: "eye"),
    CommandButton(id: .addToFavorites, symbol: "star"),
    CommandButton(id: .showInFinder, symbol: "macwindow"),
    CommandButton(
      id: .toggleLock, symbol: "lock", onSymbol: "lock.fill", isOn: \.selectionIsLocked,
      followsPane: true),
    CommandButton(id: .undo, symbol: "arrow.uturn.backward"),
    CommandButton(id: .redo, symbol: "arrow.uturn.forward"),
    // The split view puts no sidebar button of its own on this toolbar.
    CommandButton(id: .toggleSidebar, symbol: "sidebar.leading"),
    // Not the eye: that is Quick Look's.
    CommandButton(
      id: .toggleHidden, symbol: "circle.dashed", onSymbol: "circle.dashed.inset.filled",
      isOn: \.includeHidden),
    CommandButton(id: .reload, symbol: "arrow.clockwise"),
    CommandButton(id: .newTab, symbol: "plus.rectangle"),
    CommandButton(id: .connectToServer, symbol: "network"),
  ]

  /// Toolbar ids of the controls that are not single commands. Kept stable
  /// across releases: a renamed id loses the user's placement.
  private enum ItemID {
    static let clipboard = "ocelot.toolbar.clipboard"
    static let viewMenu = "ocelot.toolbar.viewMenu"
    static let newMenu = "ocelot.toolbar.newMenu"
    static let pasteMenu = "ocelot.toolbar.pasteMenu"
    static let viewMode = "ocelot.toolbar.viewMode"
    static let sort = "ocelot.toolbar.sort"
  }

  var body: some CustomizableToolbarContent {
    ToolbarItem(id: CommandID.goBack.rawValue, placement: .navigation) {
      command(.goBack, "chevron.backward")
    }
    ToolbarItem(id: CommandID.goForward.rawValue, placement: .navigation) {
      command(.goForward, "chevron.forward")
    }
    ToolbarItem(id: CommandID.goUp.rawValue, placement: .navigation) {
      command(.goUp, "arrow.turn.left.up")
    }

    trailingAlignment
    ToolbarItem(id: CommandID.newFolder.rawValue, placement: .primaryAction) {
      command(.newFolder, "folder.badge.plus")
    }
    ToolbarItem(id: ItemID.clipboard, placement: .primaryAction) {
      ToolbarClipboardGroup(window: window, registry: registry)
    }
    ToolbarItem(id: CommandID.moveToTrash.rawValue, placement: .primaryAction) {
      command(.moveToTrash, "trash")
    }
    groupGap
    ToolbarItem(id: ItemID.viewMode, placement: .primaryAction) {
      ToolbarViewSwitcher(window: window, registry: registry)
    }
    ToolbarItem(id: ItemID.sort, placement: .primaryAction) {
      ToolbarSortMenu(window: window, registry: registry)
    }
    ToolbarItem(id: CommandID.getInfo.rawValue, placement: .primaryAction) {
      // Properties (⌥⌘I): the icon fills while the panel is open.
      ToolbarCommandButton(window: window, registry: registry, id: .getInfo) { window in
        window.inspectorPresented ? "info.circle.fill" : "info.circle"
      }
    }

    paletteOnly
  }

  @ToolbarContentBuilder
  private var paletteOnly: some CustomizableToolbarContent {
    ToolbarItem(id: ItemID.newMenu, placement: .primaryAction) {
      ToolbarNewMenu(window: window, registry: registry)
    }
    .defaultCustomization(.hidden)
    ToolbarItem(id: ItemID.pasteMenu, placement: .primaryAction) {
      ToolbarPasteMenu(window: window, registry: registry)
    }
    .defaultCustomization(.hidden)
    ToolbarItem(id: ItemID.viewMenu, placement: .primaryAction) {
      ToolbarViewMenu(window: window, registry: registry)
    }
    .defaultCustomization(.hidden)
    ForEach(Self.paletteCommands) { entry in
      ToolbarItem(id: entry.id.rawValue, placement: .primaryAction) {
        ToolbarCommandButton(
          window: window, registry: registry, id: entry.id, followsPane: entry.followsPane
        ) { window in entry.symbol(for: window.activePane) }
      }
      .defaultCustomization(.hidden)
    }
    moduleItems
  }

  /// What a module (Pro) offers; the core names none of it.
  @ToolbarContentBuilder
  private var moduleItems: some CustomizableToolbarContent {
    ForEach(moduleOffers) { offer in
      ToolbarItem(id: offer.id.rawValue, placement: .primaryAction) {
        ToolbarCommandButton(window: window, registry: registry, id: offer.id) { window in
          let checked = registry.isChecked(offer.id, pane: window.activePane) == true
          return checked ? offer.checkedSymbol ?? offer.symbol : offer.symbol
        }
      }
      .defaultCustomization(.hidden)
    }
    ForEach(registry.toolbarChoiceOffers) { offer in
      ToolbarItem(id: offer.id, placement: .primaryAction) {
        ToolbarChoiceSwitcher(window: window, registry: registry, offer: offer)
      }
      .defaultCustomization(.hidden)
    }
  }

  /// A module's offers, without the commands this toolbar has already:
  /// two toolbar items with one id would be one item to AppKit.
  private var moduleOffers: [ToolbarOffer] {
    registry.toolbarOffers.filter { !Self.ownCommandIDs.contains($0.id) }
  }

  /// Built-ins this toolbar shows in some form, single Cut, Copy and Paste
  /// included: a module cannot bring them back.
  private static let ownCommandIDs: Set<CommandID> = Set(
    [.goBack, .goForward, .goUp, .newFolder, .moveToTrash, .getInfo]
      + [.cut, .copy, .paste] + paletteCommands.map(\.id))

  /// A flexible space after navigation pushes the rest to the trailing edge.
  @ToolbarContentBuilder
  private var trailingAlignment: some CustomizableToolbarContent {
    if #available(macOS 26.0, *) {
      ToolbarSpacer(.flexible, placement: .primaryAction)
    }
  }

  /// One fixed space, before View ▾. Since macOS 26 it splits the shared glass
  /// capsule, which is the separator there (NSToolbar's own separator item is
  /// ignored since 10.7). Declared once on purpose: every declared spacer is a
  /// palette entry of its own, and the user can add this one as often as they like.
  @ToolbarContentBuilder
  private var groupGap: some CustomizableToolbarContent {
    if #available(macOS 26.0, *) {
      ToolbarSpacer(.fixed, placement: .primaryAction)
    }
  }

  private func command(_ id: CommandID, _ symbol: String) -> ToolbarCommandButton {
    ToolbarCommandButton(window: window, registry: registry, id: id, symbol: symbol)
  }
}

/// The browser toolbar and the search field, on the detail column.
struct BrowserToolbar: ViewModifier {
  let window: WindowState
  let registry: CommandRegistry

  func body(content: Content) -> some View {
    content
      // Customizable (View ▸ Customize Toolbar…); AppKit saves the layout under this id.
      .toolbar(id: "ocelot.browser") {
        BrowserToolbarItems(window: window, registry: registry)
      }
      // Native search field (the system's own look and shortcuts); bound to the active pane.
      .searchable(
        text: searchBinding("toolbar.searchText", \.searchText),
        isPresented: searchBinding("toolbar.searchPresented", \.isSearchFieldPresented),
        placement: .toolbar, prompt: "Search")
  }

  /// The field follows the active pane through a derived value, like the
  /// toolbar's items; a write reads it back at once, or the field would show
  /// the old text until the next turn and drop what was typed.
  private func searchBinding<Value: Equatable>(
    _ key: String, _ property: ReferenceWritableKeyPath<PaneModel, Value>
  ) -> Binding<Value> {
    let derived = window.derivedValue(key) { $0.activePane[keyPath: property] }
    return Binding(
      get: { derived.value },
      set: { [window] value in
        window.activePane[keyPath: property] = value
        derived.refresh()
      })
  }
}
