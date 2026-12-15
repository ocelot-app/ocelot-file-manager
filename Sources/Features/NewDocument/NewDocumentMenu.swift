import SwiftUI

/// File ▸ New ▸ and the empty-area New ▸. The document types are
/// registry commands; the Templates ▸ entries are built from the folder's
/// current contents, like Open With ▸, and share the document commands'
/// enabled state.
struct NewDocumentMenu: View {
  let registry: CommandRegistry
  let pane: PaneModel?
  /// The empty-area menu clears the selection so only the new item ends up selected.
  var clearsSelection = false
  var templates: TemplateLibrary = .shared

  var canCreate: Bool {
    registry.isEnabled(.newDocument(.text), pane: pane, selection: [])
  }

  var body: some View {
    Menu("New") { NewDocumentItems(menu: self) }
  }

  func item(_ id: CommandID) -> some View {
    Button(registry.title(for: id)) {
      if clearsSelection { pane?.selection = [] }
      registry.perform(id, pane: pane)
    }
    .disabled(!registry.isEnabled(id, pane: pane, selection: []))
  }
}

/// The document kinds and Templates ▸ without the enclosing New ▸, for menus
/// that already say "New" (the toolbar's New ▾).
struct NewDocumentItems: View {
  let menu: NewDocumentMenu

  var body: some View {
    ForEach(DocumentKind.allCases, id: \.self) { kind in
      menu.item(.newDocument(kind))
    }
    Divider()
    Menu("Templates") {
      if menu.templates.templates.isEmpty {
        Text("No Templates").foregroundStyle(.secondary)
      }
      ForEach(menu.templates.templates, id: \.self) { template in
        Button {
          if menu.clearsSelection { menu.pane?.selection = [] }
          menu.pane?.createFromTemplate(template)
        } label: {
          Label {
            Text(verbatim: template.lastPathComponent)
          } icon: {
            Image(nsImage: IconProvider.icon(for: template))
          }
        }
        .disabled(!menu.canCreate)
      }
      if menu.templates.isTruncated {
        Text("More in the Templates folder").foregroundStyle(.secondary)
      }
      Divider()
      menu.item(.openTemplatesFolder)
    }
  }
}
