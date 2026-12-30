import SwiftUI

/// The question a locked item raises, attached to the pane — and to the
/// Batch Rename sheet, which asks it while it is still open: a window shows
/// one presentation at a time, so the pane's own waits under the sheet.
extension View {
  func permissionPrompts(_ model: PaneModel, overBatchRename: Bool = false) -> some View {
    modifier(PermissionPrompts(model: model, overBatchRename: overBatchRename))
  }
}

private struct PermissionPrompts: ViewModifier {
  @Bindable var model: PaneModel
  let overBatchRename: Bool

  func body(content: Content) -> some View {
    content
      .confirmationDialog(
        lockedTitle,
        isPresented: Binding(
          get: {
            model.lockedItemsPrompt != nil && (model.batchRename != nil) == overBatchRename
          },
          set: { if !$0 { decide(.cancel) } }),
        titleVisibility: .visible
      ) {
        Button("Unlock and Continue") { decide(.unlockAndContinue) }
        if model.lockedItemsPrompt?.canSkip == true {
          Button("Skip Locked Items") { decide(.skip) }
        }
        Button("Cancel", role: .cancel) { decide(.cancel) }
      } message: {
        if model.lockedItemsPrompt?.canUndo == false {
          Text("Locked items can’t be renamed, moved or deleted.")
        } else {
          Text("Locked items can’t be renamed, moved or deleted. Undo locks them again.")
        }
      }
  }

  private func decide(_ choice: LockedItemsPrompt.Choice) {
    model.lockedItemsPrompt?.decide(choice)
    model.lockedItemsPrompt = nil
  }

  private var lockedTitle: String {
    guard let prompt = model.lockedItemsPrompt else { return "" }
    if prompt.locked.count == 1, let name = prompt.locked.first?.lastPathComponent {
      return String(localized: "“\(NameDirection.isolated(name))” is locked.")
    }
    return String(localized: "\(prompt.locked.count) items are locked.")
  }
}
