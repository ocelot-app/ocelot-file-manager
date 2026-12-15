import SwiftUI

/// The pane's sheets and questions: archive passwords, link targets, Batch
/// Rename, a module's sheet, broken links, extraction size, Trash and permanent delete,
/// locked items, Apply to All Folders, and failures.
struct PaneDialogs: ViewModifier {
  @Bindable var model: PaneModel

  func body(content: Content) -> some View {
    content
      .sheet(
        item: Binding(
          get: { model.passwordPrompt }, set: { if $0 == nil { model.passwordPrompt = nil } })
      ) { prompt in
        ArchivePasswordSheet(
          prompt: prompt, submit: { model.submitPassword($0, for: prompt) },
          cancel: { model.passwordPrompt = nil })
      }
      .sheet(
        item: Binding(
          get: { model.linkTargetEdit }, set: { if $0 == nil { model.linkTargetEdit = nil } })
      ) { edit in
        LinkTargetSheet(
          edit: edit, commit: { model.commitLinkTarget($0) }, cancel: { model.linkTargetEdit = nil }
        )
      }
      .sheet(
        item: Binding(get: { model.batchRename }, set: { if $0 == nil { model.batchRename = nil } })
      ) { batch in
        BatchRenameSheet(
          model: batch, pane: model, rename: { model.commitBatchRename() },
          cancel: { model.batchRename = nil })
      }
      .sheet(
        item: Binding(get: { model.moduleSheet }, set: { if $0 == nil { model.moduleSheet = nil } })
      ) { sheet in
        sheet.content()
      }
      .alert(
        brokenLinkTitle,
        isPresented: Binding(
          get: { model.brokenLink != nil },
          set: { if !$0 { model.brokenLink = nil } }),
        presenting: model.brokenLink
      ) { prompt in
        Button("Move Link to Trash", role: .destructive) { model.trashBrokenLink(prompt) }
        Button("Edit Link Target…") { model.beginEditingLinkTarget(prompt.item) }
        Button("Cancel", role: .cancel) { model.brokenLink = nil }
      } message: { prompt in
        Text(Self.brokenLinkMessage(prompt))
      }
      .confirmationDialog(
        extractionTitle,
        isPresented: Binding(
          get: { model.pendingExtraction != nil },
          set: { if !$0 { model.pendingExtraction = nil } }),
        titleVisibility: .visible
      ) {
        Button("Extract") { model.confirmPendingExtraction() }
        Button("Cancel", role: .cancel) { model.pendingExtraction = nil }
      } message: {
        Text("The extracted files will take this much space on disk.")
      }
      .background { TrashConfirmation(model: model) }
      .confirmationDialog(
        deleteTitle,
        isPresented: Binding(
          get: { model.pendingPermanentDelete != nil },
          set: { if !$0 { model.pendingPermanentDelete = nil } }),
        titleVisibility: .visible
      ) {
        Button("Delete Permanently", role: .destructive) { model.confirmPermanentDelete() }
        // Nothing brings these items back, so Return must not be the way to lose them:
        // deleting takes a click (or Tab and Space).
        Button("Cancel", role: .cancel) { model.pendingPermanentDelete = nil }
          .keyboardShortcut(.defaultAction)
      } message: {
        Text(model.pendingDeleteMessage)
      }
      .permissionPrompts(model)
      .alert(
        "Make all folders look like this one?", isPresented: $model.confirmingApplyToAllFolders
      ) {
        Button("Cancel", role: .cancel) {}
        Button("Apply to All Folders") { model.applyViewToAllFolders() }
      } message: {
        Text(
          "The view, columns and sorting of this folder become the default. Every folder's own view settings will be forgotten."
        )
      }
      .alert(
        "Operation Failed",
        isPresented: Binding(
          get: { model.alertMessage != nil },
          set: { if !$0 { model.alertMessage = nil } })
      ) {
        Button("OK", role: .cancel) { model.alertMessage = nil }
      } message: {
        Text(model.alertMessage ?? "")
      }
  }

  private var extractionTitle: String {
    guard let pending = model.pendingExtraction else { return "" }
    return String(localized: "Extract \(Formatters.fileSize.string(fromByteCount: pending.bytes))?")
  }

  private var brokenLinkTitle: String {
    guard let name = model.brokenLink?.item.name else { return "" }
    return String(localized: "“\(NameDirection.isolated(name))” can’t be opened")
  }

  static func brokenLinkMessage(_ prompt: BrokenLinkPrompt) -> String {
    let target = prompt.item.link?.targetURL?.path ?? prompt.item.link?.rawTarget ?? ""
    if prompt.item.link?.target == .cycle {
      return String(
        localized:
          "The link points to itself through a chain of links (“\(NameDirection.isolated(target))”)."
      )
    }
    return String(localized: "The original “\(NameDirection.isolated(target))” no longer exists.")
  }

  private var deleteTitle: String {
    let count = model.pendingPermanentDelete?.count ?? 0
    if count == 1, let name = model.pendingPermanentDelete?.first?.name {
      return String(localized: "Delete “\(NameDirection.isolated(name))” permanently?")
    }
    return String(localized: "Delete \(count) items permanently?")
  }
}

/// "Move to the Trash?" for Delete. On a view of its own: its "Do not ask
/// again" toggle covers every dialog presented within the view it is on, and
/// must not reach the permanent-delete question.
private struct TrashConfirmation: View {
  @Bindable var model: PaneModel
  @AppStorage(AppSettings.Key.confirmTrash) private var confirmTrash = true

  private var title: String {
    let targets = model.pendingTrash ?? []
    if targets.count == 1, let name = targets.first?.name {
      return String(localized: "Move “\(NameDirection.isolated(name))” to the Trash?")
    }
    return String(localized: "Move \(targets.count) items to the Trash?")
  }

  var body: some View {
    Color.clear
      .confirmationDialog(
        title,
        isPresented: Binding(
          get: { model.pendingTrash != nil },
          set: { if !$0 { model.pendingTrash = nil } }),
        titleVisibility: .visible
      ) {
        Button("Move to Trash") { model.confirmTrash() }
        Button("Cancel", role: .cancel) { model.pendingTrash = nil }
      } message: {
        Text("You can put it back with Undo.")
      }
      .dialogSuppressionToggle(
        isSuppressed: Binding(get: { !confirmTrash }, set: { confirmTrash = !$0 }))
  }
}
