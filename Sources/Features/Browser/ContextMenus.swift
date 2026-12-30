import SwiftUI

/// Selection context menu RENDERED from CommandRegistry through
/// `SelectionMenuLayout`: sections in CommandSection order, each item's
/// title/enabled/action from the registry. A command that does not apply to
/// the items here is left out, one that must wait is dimmed
/// (`CommandRegistry.isApplicable`). Only the Open With ▸ and Tags ▸ submenus
/// are hand-built. The Extensions section holds plugin commands.
struct SelectionContextMenu: View {
  @Bindable var model: PaneModel
  let ids: Set<FileItem.ID>
  @Environment(CommandRegistry.self) private var registry

  var body: some View {
    let selected = model.items(for: ids)
    let sections = SelectionMenuLayout.sections(
      registry: registry, pane: model, selection: selected,
      alternates: .init(
        deletesPermanently: InputState.isShiftDown, opensInNewWindow: InputState.isOptionDown))
    ForEach(Array(sections.enumerated()), id: \.offset) { _, entries in
      Section {
        ForEach(entries, id: \.self) { entry in
          switch entry {
          case .command(let id): item(id, selected)
          case .openWith: OpenWithMenu(model: model, selection: selected)
          case .tags: TagsMenu(model: model, selection: selected)
          }
        }
      }
    }
  }

  private func item(_ id: CommandID, _ selected: [FileItem]) -> some View {
    Button(registry.title(for: id, pane: model, selection: selected)) {
      if id == .getInfo, model.window?.takePropertiesFromRow() == true {
        model.selection = ids
        return
      }
      model.selection = ids
      registry.perform(id, pane: model)
    }
    .disabled(!registry.isEnabled(id, pane: model, selection: selected))
  }
}

/// Empty-area context menu: every item is still a registry command. New
/// Folder, New ▸ and Paste always show, dimmed when the folder takes nothing
/// (read-only, an archive) or there is nothing to paste: they are what this
/// menu is opened for, and a dimmed one says why it cannot run. The others
/// are left out where they do not apply.
struct BackgroundContextMenu: View {
  @Bindable var model: PaneModel
  @Environment(CommandRegistry.self) private var registry

  var body: some View {
    item(.newFolder)
    NewDocumentMenu(registry: registry, pane: model, clearsSelection: true)
    item(.paste)
    itemIfApplicable(.pasteAlias)
    itemIfApplicable(.pasteSymbolicLink)
    Divider()
    itemIfApplicable(.addToFavorites)
    item(.getInfo)
    Divider()
    // A module's empty-area commands that apply here, if one is installed.
    if !registry.moduleSections(.background, applicableTo: model, selection: []).isEmpty {
      ModuleMenuItems(
        menu: .background, registry: registry, pane: model, selection: [],
        hidesInapplicable: true, prepare: { model.selection = [] })
      Divider()
    }
    Menu("Sort By") {
      item(.sortByName)
      item(.sortBySize)
      item(.sortByDate)
      item(.sortByKind)
      Divider()
      item(.sortReverse)
    }
    Menu("View") {
      item(.viewGridSmall)
      item(.viewGridMedium)
      item(.viewGridLarge)
      item(.viewList)
      item(.viewGallery)
    }
    // Plugins last, as in the selection menu.
    let plugins = registry.backgroundPluginCommands.filter {
      registry.isApplicable($0.id, pane: model, selection: [])
    }
    if !plugins.isEmpty {
      Divider()
      ForEach(plugins, id: \.id) { descriptor in
        item(descriptor.id)
      }
    }
  }

  private func item(_ id: CommandID) -> some View {
    Button(registry.title(for: id)) {
      if id == .getInfo, model.window?.takePropertiesFromRow() == true {
        model.selection = []
        return
      }
      model.selection = []
      registry.perform(id, pane: model)
    }
    .disabled(!registry.isEnabled(id, pane: model, selection: []))
  }

  @ViewBuilder
  private func itemIfApplicable(_ id: CommandID) -> some View {
    if registry.isApplicable(id, pane: model, selection: []) { item(id) }
  }
}

/// Open With ▸ — computed lazily when the submenu is built: the apps (once),
/// then Other… (any app, once). The default for a whole type is changed in
/// Properties only.
struct OpenWithMenu: View {
  let model: PaneModel
  let selection: [FileItem]
  /// Other… for items that are not the pane's selection (a sidebar row).
  var openWithOther: (() -> Void)?
  @Environment(CommandRegistry.self) private var registry

  /// Files and packages on disk only: for plain folders LaunchServices returns
  /// every app that accepts "public.folder" (the system file manager, players,
  /// chat apps…): noise, not a choice, and the system file managers offer none.
  static func applies(to selection: [FileItem]) -> Bool {
    guard let first = selection.first else { return false }
    return first.url.isFileURL && !selection.contains(where: \.isNavigable)
  }

  var body: some View {
    if let first = selection.first, Self.applies(to: selection) {
      Menu("Open With") {
        let apps = WorkspaceService.applications(toOpen: first.url)
        if apps.isEmpty {
          Text("No Applications").foregroundStyle(.secondary)
        }
        ForEach(apps) { app in
          Button {
            WorkspaceService.open(selection.map(\.url), with: app)
          } label: {
            appLabel(app)
          }
        }
        Divider()
        Button(registry.title(for: .openWithOther)) {
          if let openWithOther {
            openWithOther()
          } else {
            // The items of this menu, which a right-click does not always select.
            model.openWithOther(selection.filter { model.canChooseApp(for: $0) })
          }
        }
        .disabled(
          openWithOther == nil && !selection.contains { model.canChooseApp(for: $0) })
      }
    }
  }

  private func appLabel(_ app: WorkspaceService.Application) -> some View {
    Label {
      Text(app.name)
    } icon: {
      Image(nsImage: IconProvider.icon(for: app.url))
    }
  }
}

/// Tags ▸ — the 7 standard tags as checkmarks for the whole selection.
struct TagsMenu: View {
  let model: PaneModel
  let selection: [FileItem]
  /// Sets or clears a tag of items that are not the pane's (a sidebar row).
  var toggle: ((String) -> Void)?

  /// Tags are extended attributes of files on disk: an archive entry or a
  /// server item has none.
  static func applies(to selection: [FileItem], in pane: PaneModel) -> Bool {
    !pane.isInsideArchive && !pane.isRemote && !selection.isEmpty
      && selection.allSatisfy(\.url.isFileURL)
  }

  var body: some View {
    if toggle != nil || Self.applies(to: selection, in: model) {
      Menu("Tags") {
        ForEach(TagService.standardTags, id: \.self) { tag in
          Toggle(
            isOn: Binding(
              get: { model.allSelected(selection, haveTag: tag) },
              set: { _ in
                if let toggle { toggle(tag) } else { model.toggleTag(tag, on: selection) }
              })
          ) {
            Label {
              Text(tag)
            } icon: {
              TagColors.menuDot(for: tag)
            }
          }
        }
      }
    }
  }
}
