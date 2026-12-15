import SwiftUI

/// "Edit Link Target…": the symlink's target as text, taken as typed
/// (a relative target stays relative to the link's folder).
struct LinkTargetSheet: View {
  @State var edit: LinkTargetEdit
  let commit: (LinkTargetEdit) -> Void
  let cancel: () -> Void

  private var isValid: Bool {
    let text = edit.text.trimmingCharacters(in: .newlines)
    return !text.isEmpty && !text.contains("\0")
      && text.utf8.count <= FileOperations.maxLinkTargetLength
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Edit Link Target").font(.headline)
      Text(
        "Where “\(NameDirection.isolated(edit.item.name))” points. A relative path is resolved from the link’s folder."
      )
      .font(.callout).foregroundStyle(.secondary)
      TextField("Target", text: $edit.text)
        .textFieldStyle(.roundedBorder)
        .frame(minWidth: 380)
        .onSubmit { if isValid { commit(edit) } }
      HStack {
        Spacer()
        Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
        Button("Change") { commit(edit) }
          .keyboardShortcut(.defaultAction)
          .disabled(!isValid)
      }
    }
    .padding(20)
  }
}
