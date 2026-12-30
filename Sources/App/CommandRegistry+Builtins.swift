import Foundation
import Observation

// MARK: - Built-ins

extension CommandRegistry {
  /// Availability rules shared by the built-in registrations.
  enum Rule {
    static let any = AvailabilityRule(minSelection: 0)
    static let atLeastOne = AvailabilityRule(minSelection: 1)
    static let exactlyOne = AvailabilityRule(minSelection: 1, maxSelection: 1)
    static let inWritableFolder = AvailabilityRule(minSelection: 0, requiresWritableDirectory: true)
    static let atLeastOneInWritableFolder = AvailabilityRule(
      minSelection: 1, requiresWritableDirectory: true)
  }

  /// A menu-bar command (View, Go, Window…).
  static func menuBar(
    _ id: CommandID, _ title: LocalizedStringResource,
    _ availability: AvailabilityRule = Rule.any
  ) -> CommandDescriptor {
    CommandDescriptor(
      id: id, title: String(localized: title), placement: .menuBar, availability: availability)
  }

  /// A context-menu item in a given section (also reachable from the menu bar).
  private static func contextMenu(
    _ id: CommandID, _ title: LocalizedStringResource, _ section: CommandSection,
    _ availability: AvailabilityRule = Rule.any
  ) -> CommandDescriptor {
    CommandDescriptor(
      id: id, title: String(localized: title), placement: .contextMenu,
      section: section, availability: availability)
  }

  /// Tab context menu: the pane passed in is the tab's active pane; the subject
  /// is that tab, not a selection.
  private static func tabMenu(
    _ id: CommandID, _ title: LocalizedStringResource, _ section: CommandSection
  ) -> CommandDescriptor {
    CommandDescriptor(
      id: id, title: String(localized: title), placement: .tabMenu, section: section,
      availability: Rule.any)
  }

  /// No change running in this pane and no name being edited — the state most file commands need.
  static let ready: PanePredicate = { !$0.isMutating && !$0.isEditingField }
  /// Mutations and tags need real files: never inside an archive.
  /// A server's list of shares is not a folder: a share is mounted, never renamed or trashed.
  private static let placeOnDisk: PanePredicate = {
    !$0.isInsideArchive && !$0.isRemote && !$0.isNetworkServerView
  }
  private static let onDisk: SelectionPredicate = { pane, _ in placeOnDisk(pane) }
  /// Rename and delete also work on a server (`PaneModel.renamesAndDeletesItems`).
  private static let whereItemsChange: SelectionPredicate = { pane, _ in
    pane.renamesAndDeletesItems
  }
  private static let readyOnDisk: PanePredicate = { ready($0) && placeOnDisk($0) }
  private static let selectedArchives: SelectionPredicate = { pane, items in
    !pane.isInsideArchive && !items.isEmpty && items.allSatisfy(\.isArchive)
  }
  /// Paste and its variants apply only with files on the clipboard.
  private static let hasFilesToPaste: PanePredicate = { $0.clipboard.hasFileURLs }

  private static func owningTab(_ pane: PaneModel) -> (window: WindowState, tab: TabState)? {
    guard let window = pane.window, let tab = window.tab(containing: pane) else { return nil }
    return (window, tab)
  }

  func registerBuiltins(undo: AppUndo, windowOpener: WindowOpener) {
    // The context menu shows them in this order.
    registerOpenCommands(windowOpener: windowOpener)
    registerArchiveCommands()
    registerInfoCommands()
    registerNavigation()
    registerViewCommands()
    registerTabCommands()
    registerTabMenu(windowOpener: windowOpener)
    registerFileMutations(undo: undo)
    registerClipboard()
    registerRename()
    registerDestructive()
    registerSorting()
    registerLinks()
    registerNewDocument()
    registerIconCommands()
    registerOpenWith()
    registerFolderViewCommands()
    registerVolumeCommands()
    registerAppMenu(windowOpener: windowOpener)
    registerTreeCommands(windowOpener: windowOpener)
  }

  /// New Tab comes first: Open does what a double-click does, so a
  /// right-click on a folder is mostly for the tab. Open in New Window is
  /// the File menu's and, with ⌥ held, takes New Tab's place in the context
  /// menu (`SelectionMenuLayout`).
  private func registerOpenCommands(windowOpener: WindowOpener) {
    // From search results both show each result in its own folder, selected there.
    register(
      Self.contextMenu(.openInNewTab, "Open in New Tab", .primary, Rule.atLeastOne),
      applicable: { pane, items in pane.canOpenElsewhere(items) }, enabled: Self.ready,
      execute: { _, pane in
        pane.openSelectionInNewTabs()
      })
    register(
      Self.contextMenu(.open, "Open", .primary, Rule.atLeastOne),
      applicable: { pane, items in items.count == 1 || pane.canRead(items) }, enabled: Self.ready,
      execute: { _, pane in pane.openSelection() })
    register(
      Self.menuBar(.openInNewWindow, "Open in New Window", Rule.atLeastOne),
      applicable: { pane, items in pane.canOpenElsewhere(items) }, enabled: Self.ready,
      execute: { _, pane in
        pane.openSelectionInNewWindows { folder, selection in
          windowOpener.open(folder, selecting: selection)
        }
      })
    // (Open With ▸ is a bespoke submenu rendered right after Open)
  }

  private func registerArchiveCommands() {
    register(
      Self.contextMenu(.compress, "Compress", .create, Rule.atLeastOneInWritableFolder),
      applicable: Self.onDisk, enabled: Self.ready
    ) { _, pane in
      pane.compressSelection()
    }
    register(
      Self.contextMenu(.extractHere, "Extract to Here", .create, Rule.atLeastOneInWritableFolder),
      applicable: Self.selectedArchives, enabled: Self.ready
    ) { _, pane in pane.extractSelectionHere() }
    register(
      Self.contextMenu(.extractTo, "Extract All…", .create, Rule.atLeastOne),
      applicable: Self.selectedArchives, enabled: Self.ready
    ) { _, pane in pane.extractSelectionChoosingFolder() }
  }

  /// Rename comes first in the group with Move to Trash: the item it
  /// changes stays, so the one that removes it is at the group's end.
  private func registerRename() {
    // One item gets the inline field, several the Batch Rename sheet,
    // which renames files on a disk only.
    register(
      Self.contextMenu(.rename, "Rename", .destructive, Rule.atLeastOne),
      applicable: { pane, items in
        items.count > 1
          ? Self.placeOnDisk(pane) : pane.renamesAndDeletesItems && pane.hasInlineRenameField
      },
      // A right-click outside the selection renames that one item: the
      // pane's selection is only the subject when it holds several.
      enabled: { Self.ready($0) && ($0.selection.count <= 1 || Self.canBatchRename($0)) },
      title: { _, items in
        items.count > 1
          ? String(localized: "Rename \(items.count) Items…") : String(localized: "Rename")
      },
      execute: { _, pane in pane.renameSelection() })
  }

  private func registerInfoCommands() {
    // Finder shows files on disk only: an archive entry, a server item or a place is none.
    // File menu and toolbar only: the context menu leaves the other file manager out.
    register(
      Self.menuBar(.showInFinder, "Show in Finder", Rule.atLeastOne),
      applicable: { _, items in items.allSatisfy(\.url.isFileURL) }, enabled: Self.ready,
      execute: { _, pane in pane.revealInFinder(pane.selection) })
    register(
      Self.contextMenu(.addToFavorites, "Add to Favorites", .favorites),
      applicable: { pane, items in
        let targets = pane.favoriteTargets(for: items)
        return targets.allSatisfy(\.isFileURL) && items.allSatisfy(\.isNavigable)
          && !targets.allSatisfy(pane.isFavorite)
      },
      execute: { _, pane in
        pane.addSelectionToFavorites()
      })
    register(
      Self.contextMenu(.quickLook, "Quick Look", .primary, Rule.atLeastOne),
      applicable: { pane, items in pane.canRead(items) },
      enabled: { !$0.isEditingField }, execute: { _, pane in pane.toggleQuickLook() })
    // Lock/Unlock: File menu only (Properties ▸ Flags has the same switch). Info section: Properties, Tags ▸ (bespoke)
    register(
      Self.menuBar(.toggleLock, "Lock", Rule.atLeastOne),
      enabled: { Self.readyOnDisk($0) && $0.canLockSelection },
      title: { pane, _ in
        pane.selectionIsLocked ? String(localized: "Unlock") : String(localized: "Lock")
      },
      execute: { _, pane in
        pane.toggleLockOfSelection()
      })
    register(Self.contextMenu(.getInfo, "Properties", .info)) { _, pane in
      pane.window?.toggleInspector()
    }
  }

  private func registerLinks() {
    let onDiskSelection: SelectionPredicate = { pane, items in
      Self.placeOnDisk(pane) && !items.isEmpty && items.allSatisfy(\.url.isFileURL)
    }
    // File menu and Properties (click the original's path); not in the context menu.
    register(
      Self.menuBar(.showOriginal, "Show Original", Rule.exactlyOne),
      enabled: { Self.ready($0) && $0.selectedLink != nil },
      execute: { _, pane in
        if let item = pane.selectedLink { pane.showOriginal(of: item) }
      })
    register(
      Self.contextMenu(.makeAlias, "Make Alias", .create, Rule.atLeastOneInWritableFolder),
      applicable: onDiskSelection, enabled: Self.ready
    ) { _, pane in
      pane.makeAliasesOfSelection()
    }
    // Offered in Properties only, not the context menu, for symlinks and aliases alike.
    register(
      Self.menuBar(.editLinkTarget, "Edit Link Target…", Rule.exactlyOne),
      enabled: { pane in Self.readyOnDisk(pane) && pane.selectedItems.first?.link != nil },
      execute: { _, pane in
        if let item = pane.selectedItems.first { pane.beginEditingLinkTarget(item) }
      })
    register(
      Self.contextMenu(.pasteAlias, "Paste Alias", .clipboard, Rule.inWritableFolder),
      applicable: { pane, _ in Self.placeOnDisk(pane) && Self.hasFilesToPaste(pane) },
      enabled: { Self.ready($0) && $0.canPaste }, execute: { _, pane in pane.pasteAlias() })
    register(
      Self.contextMenu(
        .pasteSymbolicLink, "Paste as Symbolic Link", .clipboard, Rule.inWritableFolder),
      applicable: { pane, _ in Self.placeOnDisk(pane) && Self.hasFilesToPaste(pane) },
      enabled: { Self.ready($0) && $0.canPaste },
      execute: { _, pane in pane.pasteSymbolicLink() })
  }

  private func registerNavigation() {
    register(
      Self.menuBar(.goBack, "Back"), enabled: { $0.canGoBack },
      execute: { _, pane in pane.goBack() })
    register(
      Self.menuBar(.goForward, "Forward"), enabled: { $0.canGoForward },
      execute: { _, pane in
        pane.goForward()
      })
    register(
      Self.menuBar(.goUp, "Up"), enabled: { $0.canGoUp },
      execute: { _, pane in
        pane.goUp()
      })
    register(Self.menuBar(.editPath, "Go to Folder…")) { _, pane in pane.isEditingPath = true }
    register(Self.menuBar(.connectToServer, "Connect to Server…")) { _, pane in
      pane.window?.connectSheetPresented = true
    }
    register(Self.menuBar(.find, "Find…")) { _, pane in pane.requestSearchFocus() }
  }

  private func registerViewCommands() {
    register(Self.menuBar(.reload, "Reload")) { _, pane in pane.hardReload() }
    // Grouped search results are one list of their own: no view mode shows in them.
    let showsModes: PanePredicate = { !$0.showsGroupedResults }
    register(
      Self.menuBar(.viewGridSmall, "as Icons (Small)"), enabled: showsModes,
      execute: { _, pane in pane.setViewMode(.gridSmall) })
    register(
      Self.menuBar(.viewGridMedium, "as Icons (Medium)"), enabled: showsModes,
      execute: { _, pane in pane.setViewMode(.gridMedium) })
    register(
      Self.menuBar(.viewGridLarge, "as Icons (Large)"), enabled: showsModes,
      execute: { _, pane in pane.setViewMode(.gridLarge) })
    register(
      Self.menuBar(.viewList, "as List"), enabled: showsModes,
      execute: { _, pane in pane.setViewMode(.list) })
    register(
      Self.menuBar(.viewGallery, "as Gallery"), enabled: showsModes,
      execute: { _, pane in pane.setViewMode(.gallery) })
    register(
      Self.menuBar(.zoomIn, "Zoom In"),
      enabled: { $0.viewMode.isGrid && $0.iconSide < ViewMode.maxIconSide },
      execute: { _, pane in pane.zoom(by: 1) })
    register(
      Self.menuBar(.zoomOut, "Zoom Out"),
      enabled: { $0.viewMode.isGrid && $0.iconSide > ViewMode.minIconSide },
      execute: { _, pane in pane.zoom(by: -1) })
    register(
      Self.menuBar(.zoomReset, "Actual Size"), enabled: { $0.viewMode.isGrid },
      execute: { _, pane in
        pane.resetZoom()
      })
    register(Self.menuBar(.toggleHidden, "Show Hidden Files")) { _, pane in
      pane.includeHidden.toggle()
      AppSettings.showHidden = pane.includeHidden  // persists across sessions
    }
    register(Self.menuBar(.toggleSidebar, "Toggle Sidebar")) { _, pane in
      pane.window?.toggleSidebar()
    }
  }

  private func registerTabCommands() {
    let severalTabs: PanePredicate = { ($0.window?.tabs.count ?? 0) > 1 }
    register(Self.menuBar(.newTab, "New Tab")) { _, pane in
      pane.window?.newTab(startingAt: pane.currentURL)
    }
    register(Self.menuBar(.closeTab, "Close Tab")) { _, pane in
      guard let (window, tab) = Self.owningTab(pane) else { return }
      if !window.close(tab) { WindowService.closeKeyWindow() }  // last tab closes the window
    }
    register(Self.menuBar(.closeWindow, "Close Window")) { _, _ in WindowService.closeKeyWindow() }
    register(Self.menuBar(.nextTab, "Show Next Tab"), enabled: severalTabs) { _, pane in
      pane.window?.selectNext()
    }
    register(Self.menuBar(.previousTab, "Show Previous Tab"), enabled: severalTabs) { _, pane in
      pane.window?.selectPrevious()
    }
  }

  private func registerTabMenu(windowOpener: WindowOpener) {
    let severalTabs: PanePredicate = { ($0.window?.tabs.count ?? 0) > 1 }
    let canCloseLeft: PanePredicate = { pane in
      guard let (window, tab) = Self.owningTab(pane) else { return false }
      return window.canCloseTabs(.left, of: tab)
    }
    let canCloseRight: PanePredicate = { pane in
      guard let (window, tab) = Self.owningTab(pane) else { return false }
      return window.canCloseTabs(.right, of: tab)
    }
    register(Self.tabMenu(.duplicateTab, "Duplicate Tab", .primary)) { _, pane in
      if let (window, tab) = Self.owningTab(pane) { window.duplicate(tab) }
    }
    // Always enabled: with several tabs the tab leaves this window; with a
    // single tab it simply opens a second window at the same folder.
    register(Self.tabMenu(.moveTabToNewWindow, "Move Tab to New Window", .primary)) { _, pane in
      guard let (window, tab) = Self.owningTab(pane) else { return }
      windowOpener.open(pane.currentURL)
      if window.tabs.count > 1 { window.close(tab) }
    }
    register(Self.tabMenu(.editTabPath, "Edit Path…", .info)) { _, pane in
      guard let (window, tab) = Self.owningTab(pane) else { return }
      window.activate(tab.id)  // the breadcrumb of a background tab is not on screen
      pane.isEditingPath = true
    }
    register(
      Self.tabMenu(.copyTabPath, "Copy Path", .info),
      applicable: { pane, _ in LocationText.address(of: pane.currentURL) != nil },
      execute: { _, pane in
        guard let address = LocationText.address(of: pane.currentURL) else { return }
        PasteboardService.shared.copyString(address)
      })
    register(Self.tabMenu(.closeOtherTabs, "Close Other Tabs", .destructive), enabled: severalTabs)
    { _, pane in
      if let (window, tab) = Self.owningTab(pane) { window.closeOtherTabs(keeping: tab) }
    }
    register(
      Self.tabMenu(.closeTabsLeft, "Close Tabs to the Left", .destructive), enabled: canCloseLeft
    ) { _, pane in
      if let (window, tab) = Self.owningTab(pane) { window.closeTabs(.left, of: tab) }
    }
    register(
      Self.tabMenu(.closeTabsRight, "Close Tabs to the Right", .destructive), enabled: canCloseRight
    ) { _, pane in
      if let (window, tab) = Self.owningTab(pane) { window.closeTabs(.right, of: tab) }
    }
  }

  private func registerFileMutations(undo: AppUndo) {
    register(Self.menuBar(.newFolder, "New Folder", Rule.inWritableFolder), enabled: Self.ready) {
      _, pane in pane.createNewFolder()
    }

    // While a text has the keyboard, Cmd+Z is the text's (TextEditingService).
    // The title names the operation ("Undo Move"), as the Edit menu does.
    register(
      Self.menuBar(.undo, "Undo"), enabled: { undo.canUndo && Self.ready($0) },
      title: { _, _ in undo.undoMenuTitle },
      execute: { _, _ in
        Task { await undo.undo() }
      })
    register(
      Self.menuBar(.redo, "Redo"), enabled: { undo.canRedo && Self.ready($0) },
      title: { _, _ in undo.redoMenuTitle },
      execute: { _, _ in
        Task { await undo.redo() }
      })

  }

  /// While a text has the keyboard, ⌘X/⌘C/⌘V/⌘A are the text's (TextEditingService).
  private func registerClipboard() {
    register(
      Self.contextMenu(.cut, "Cut", .clipboard, Rule.atLeastOne), applicable: Self.onDisk,
      enabled: Self.ready
    ) { _, pane in pane.cutSelection() }
    register(
      Self.contextMenu(.copy, "Copy", .clipboard, Rule.atLeastOne),
      applicable: { pane, items in pane.canRead(items) }, enabled: Self.ready,
      execute: { _, pane in pane.copySelection() })
    register(
      Self.contextMenu(.paste, "Paste", .clipboard, Rule.inWritableFolder),
      applicable: { pane, _ in Self.hasFilesToPaste(pane) },
      enabled: { Self.ready($0) && $0.canPaste },
      execute: { _, pane in pane.paste() })
    register(
      // File menu and ⌘D only: Copy and Paste already cover it in the context menu.
      Self.menuBar(.duplicate, "Duplicate", Rule.atLeastOneInWritableFolder),
      applicable: Self.onDisk,
      enabled: { Self.ready($0) && $0.operations.acceptsTransfer(into: $0.currentURL) },
      execute: { _, pane in pane.duplicateSelection() })
    register(
      Self.menuBar(.selectAll, "Select All"), enabled: { !$0.isEditingField },
      execute: { _, pane in
        pane.selectAll()
      })

  }

  /// Move to Trash (Shift makes it Delete Permanently: the menu builder swaps them).
  /// The title names where the items go, so no one reads "Delete" as gone.
  /// A server has no Trash: there the question says that the items go at once.
  private func registerDestructive() {
    register(
      Self.contextMenu(.moveToTrash, "Move to Trash", .destructive, Rule.atLeastOne),
      applicable: Self.whereItemsChange,
      enabled: Self.ready,
      title: { pane, _ in
        pane.isRemote ? String(localized: "Delete") : String(localized: "Move to Trash")
      },
      execute: { _, pane in pane.requestTrash() })
    register(
      Self.menuBar(.deletePermanently, "Delete Permanently…", Rule.atLeastOne),
      applicable: Self.whereItemsChange,
      enabled: Self.ready
    ) { _, pane in
      pane.requestPermanentDelete()
    }
  }

  /// Search results span folders, each checked when its rename runs; a
  /// folder listing must be writable for its items to get new names.
  private static func canBatchRename(_ pane: PaneModel) -> Bool {
    pane.canStartMutation && (pane.showsSearchResults || pane.directoryWritable)
  }

  // Sort By (empty-area menu + View menu + toolbar)
  private func registerSorting() {
    register(Self.menuBar(.sortByName, "Name")) { _, pane in pane.setSort(field: .name) }
    register(Self.menuBar(.sortBySize, "Size")) { _, pane in pane.setSort(field: .size) }
    register(Self.menuBar(.sortByDate, "Date Modified")) { _, pane in
      pane.setSort(field: .dateModified)
    }
    register(Self.menuBar(.sortByKind, "Kind")) { _, pane in pane.setSort(field: .kind) }
    register(Self.menuBar(.sortReverse, "Reverse Order")) { _, pane in pane.toggleSortDirection() }
    register(Self.menuBar(.sortFoldersFirst, "Folders First")) { _, pane in
      pane.toggleFoldersFirst()
    }
  }
}
