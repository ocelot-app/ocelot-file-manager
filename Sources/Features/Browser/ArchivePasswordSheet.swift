import SwiftUI

/// Asks once for a protected zip's password; the model keeps it for the session.
struct ArchivePasswordSheet: View {
  let prompt: PasswordPrompt
  let submit: (String) -> Void
  let cancel: () -> Void
  @State private var password = ""

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("“\(NameDirection.isolated(prompt.archive.lastPathComponent))” is password-protected")
        .font(.headline)
      Text("The password is kept only while Ocelot is running.").font(.callout).foregroundStyle(
        .secondary)
      SecureField("Password", text: $password)
        .textFieldStyle(.roundedBorder)
        .onSubmit { if !password.isEmpty { submit(password) } }
      HStack {
        Spacer()
        Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
        Button("Unlock") { submit(password) }
          .keyboardShortcut(.defaultAction)
          .disabled(password.isEmpty)
      }
    }
    .padding(20)
    .frame(width: 360)
  }
}
