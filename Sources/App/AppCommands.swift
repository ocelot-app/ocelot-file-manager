import SwiftUI

/// Menu structure is hand-written (mostly static); every action body goes through
/// the registry and every enabled-state comes from it — no logic in menu closures.
struct AppCommands: Commands {
  let registry: CommandRegistry
  @Environment(\.openSettings) private var openSettings
  let undo: AppUndo
  @FocusedValue(\.activePane) private var focusedPane: PaneModel?

  /// The pane the items act on, asked again when an item is chosen.
  private var pane: PaneModel? { focusedPane?.forMenuBar }

  var body: some Commands {
    appItems
    fileItems
    windowItems
    editItems
    viewItems
    toolsMenu
    pluginsMenu
    goMenu
  }

  /// The app menu's first group; these work with every window closed.
  @CommandsBuilder private var appItems: some Commands {
    CommandGroup(replacing: .appInfo) {
      appItem(.about)
      appItem(.checkForUpdates)
    }
    CommandGroup(after: .help) {
      appItem(.welcome)
    }
  }

  /// File: new, open, the selection, Close.
  @CommandsBuilder private var fileItems: some Commands {
    CommandGroup(after: .newItem) {
      item(.newTab)
      Divider()
      item(.newFolder)
      NewDocumentMenu(registry: registry, pane: pane)
      item(.open)
      if let pane { OpenWithMenu(model: pane, selection: pane.selectedItems).environment(registry) }
      item(.openInNewTab)
      item(.openInNewWindow)
      item(.showInFinder)
      Divider()
      item(.rename)
      item(.duplicate)
      item(.makeAlias)
      item(.showOriginal)
      item(.compress)
      item(.addToFavorites)
      item(.quickLook)  // Space is handled in the pane, not as a menu shortcut
      item(.toggleLock)
      item(.ejectVolume)
      item(.getInfo)
      ModuleMenuItems(menu: .file, registry: registry, pane: pane)
      Divider()
      item(.moveToTrash)
      item(.deletePermanently)
    }

    // The system "Close" (⌘W) is replaced: ⌘W closes the tab, the last tab closes the window.
    CommandGroup(replacing: .saveItem) {
      if pane == nil {
        // Settings and other windows without a pane: plain Close on ⌘W. A
        // sheet has no Close, so there the key does nothing.
        Button("Close") { WindowService.closeKeyWindow() }.keyboardShortcut("w")
      } else {
        item(.closeTab)
      }
      item(.closeWindow)
    }
  }

  /// Window: tab switching and the tab menu.
  @CommandsBuilder private var windowItems: some Commands {
    CommandGroup(before: .windowList) {
      item(.previousTab)
      item(.nextTab)
      Divider()
      tabItem(.duplicateTab)
      tabItem(.closeOtherTabs)
      Divider()
      appItem(.serverChanges)
      Divider()
    }
  }

  /// Edit: the clipboard and Undo/Redo.
  @CommandsBuilder private var editItems: some Commands {
    CommandGroup(replacing: .pasteboard) {
      item(.cut, textAction: .cut)
      item(.copy, textAction: .copy)
      item(.paste, textAction: .paste)
      item(.pasteAlias)
      item(.pasteSymbolicLink)
      Divider()
      item(.selectAll, textAction: .selectAll)
    }

    CommandGroup(replacing: .undoRedo) {
      // While text is edited, Undo is the text's: the file step's name would mislead.
      item(.undo, title: editsText ? nil : undo.undoMenuTitle, textAction: .undo)
      item(.redo, title: editsText ? nil : undo.redoMenuTitle, textAction: .redo)
      // Cmd+Y also redoes: a habit users bring from other systems (hidden alias, same action).
      Button(undo.redoMenuTitle) { registry.perform(.redo, pane: pane) }
        .keyboardShortcut("y", modifiers: .command)
        .disabled(!registry.isEnabled(.redo, pane: pane))
        .hidden()
    }
  }

  /// View: layout, zoom, sorting, the folder view, search, hidden files.
  @CommandsBuilder private var viewItems: some Commands {
    CommandGroup(after: .toolbar) {
      Section {
        item(.viewGridSmall)
        item(.viewGridMedium)
        item(.viewGridLarge)
        item(.viewList)
        item(.viewGallery)
      }
      Section {
        item(.zoomIn)
        item(.zoomOut)
        item(.zoomReset)
      }
      Section {
        Menu("Sort By") {
          item(.sortByName)
          item(.sortBySize)
          item(.sortByDate)
          item(.sortByKind)
          Divider()
          item(.sortReverse)
          item(.sortFoldersFirst)
        }
      }
      Section {
        item(.resetFolderView)
        item(.applyViewToAllFolders)
      }
      Section {
        // A module's view commands, if one is installed.
        ModuleMenuItems(menu: .view, registry: registry, pane: pane)
      }
      Section {
        item(.find)
      }
      Section {
        hiddenToggle
        item(.reload)
        item(.toggleSidebar)
      }
    }
  }

  @CommandsBuilder private var toolsMenu: some Commands {
    // A module's tools; the core registers none and shows no Tools menu.
    if !registry.moduleSections(.tools).isEmpty {
      CommandMenu("Tools") {
        ModuleMenuItems(menu: .tools, registry: registry, pane: pane)
      }
    }
  }

  @CommandsBuilder private var pluginsMenu: some Commands {
    // Rendered from the registry; AvailabilityRule drives enabled-state (no plugin calls).
    CommandMenu("Plugins") {
      if registry.pluginCommands.isEmpty {
        Button("No Plugins Installed") {}.disabled(true)
      } else {
        ForEach(registry.pluginCommands, id: \.id) { descriptor in
          item(descriptor.id)
        }
      }
      Divider()
      Button("Plugins Settings…") {
        // The `showSettingsWindow:` selector is a no-op on macOS 14+; the
        // environment action is the supported way to open the Settings scene.
        UserDefaults.standard.set(
          SettingsView.SettingsTab.plugins.rawValue, forKey: AppSettings.Key.settingsTab)
        openSettings()
      }
    }
  }

  @CommandsBuilder private var goMenu: some Commands {
    CommandMenu("Go") {
      item(.goBack)
      item(.goForward)
      item(.goUp)
      Divider()
      item(.editPath)
      item(.connectToServer)
    }

  }

  /// A checkmark item: the menu shows whether hidden files are on.
  @ViewBuilder private var hiddenToggle: some View {
    let toggle = Toggle(isOn: hiddenBinding) { Text(registry.title(for: .toggleHidden)) }
      .disabled(!registry.isEnabled(.toggleHidden, pane: pane))
    if let shortcut = BuiltinShortcut.of(.toggleHidden) {
      toggle.keyboardShortcut(shortcut.key, modifiers: shortcut.modifiers)
    } else {
      toggle
    }
  }

  private var hiddenBinding: Binding<Bool> {
    Binding(
      get: { pane?.includeHidden ?? false },
      set: { _ in registry.perform(.toggleHidden, pane: pane) })
  }

  private func appItem(_ id: CommandID) -> some View {
    Button(registry.title(for: id)) { registry.performAppAction(id) }
  }

  /// A field of the pane is being edited, or no pane is in front (Settings,
  /// a sheet): the Edit items may then belong to a text field.
  private var editsText: Bool { pane?.isEditingText ?? true }

  /// Tab-surface commands target the active tab (its active pane).
  private func tabItem(_ id: CommandID) -> some View {
    Button(registry.title(for: id)) { registry.perform(id, pane: pane, surface: .tab) }
      .disabled(!registry.isEnabled(id, pane: pane, surface: .tab))
  }

  /// One menu item: title and shortcut (if any) from the registry. With a
  /// `textAction` the item acts on the text that has the keyboard first, and
  /// stays enabled while text may be edited (TextEditingService).
  @ViewBuilder
  private func item(
    _ id: CommandID, title: String? = nil, textAction: TextEditingService.Action? = nil
  ) -> some View {
    let button = Button(title ?? registry.title(for: id, pane: pane)) {
      if let textAction, TextEditingService.perform(textAction) { return }
      registry.perform(id, pane: pane)
    }
    .disabled(!registry.isEnabledInMenuBar(id, pane: pane) && !(textAction != nil && editsText))
    if let shortcut = registry.shortcut(for: id) {
      button.keyboardShortcut(shortcut.key, modifiers: shortcut.modifiers)
    } else {
      button
    }
  }
}
