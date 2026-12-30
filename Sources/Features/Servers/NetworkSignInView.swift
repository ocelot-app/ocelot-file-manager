import SwiftUI

/// The pane's sign-in to a file server whose shares it lists: name and
/// password (kept for this run, in the Keychain if asked), guest access, or —
/// for a Mac — the Apple Account, through the system's own window.
struct NetworkSignInView: View {
  let model: PaneModel
  let guest: NetworkGuestAccess
  /// The status the last account typed here got; nil before one was tried.
  let refused: Int32?
  var canUseAppleAccount = false
  /// Shown as Connect As… over the shares: it can be closed without connecting.
  var asSheet = false
  @State private var name = NSFullUserName()
  @State private var password = ""
  @State private var remember = true

  var body: some View {
    VStack(spacing: 14) {
      Image(systemName: "person.badge.key")
        .font(.system(size: 34))
        .foregroundStyle(.secondary)
      Text("Sign in to “\(NameDirection.isolated(model.title))”").font(.headline)
      if let refused {
        Text(NetworkStatus.message(for: refused))
          .foregroundStyle(.red)
      } else if case .refused(let status) = guest {
        Text(
          "This computer did not let a guest in (\(String(status))). Enter the name and password of an account on it."
        )
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .frame(maxWidth: 420)
      } else {
        Text("Enter the name and password of an account on that computer.")
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
      }
      Form {
        TextField("Name", text: $name)
        SecureField("Password", text: $password)
        Toggle("Remember this password in my keychain", isOn: $remember)
      }
      .frame(width: 320)
      HStack {
        if asSheet {
          Button("Cancel", role: .cancel) { model.networkSignInShown = false }
            .keyboardShortcut(.cancelAction)
        }
        if canUseAppleAccount {
          Button("Sign In with Apple Account…") { model.signInWithAppleAccount() }
            .help("Opens the system’s window, where you choose the shared folders to connect")
        }
        if guest != .unavailable {
          Button("Connect as Guest") { model.signInAsGuest() }
        }
        Button("Connect") { model.signIn(name: name, password: password, remember: remember) }
          .keyboardShortcut(.defaultAction)
          .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
    .padding(24)
    .frame(maxWidth: asSheet ? nil : .infinity, maxHeight: asSheet ? nil : .infinity)
  }
}

/// Above a server's shares: who Ocelot is connected as, and Connect As… to
/// see what an account may see (a guest usually sees only the public folder).
struct NetworkServerBar: View {
  @Bindable var model: PaneModel

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "person.crop.circle").foregroundStyle(.secondary)
      switch model.networkConnection {
      case .guest?: Text("Connected as Guest")
      case .account?: Text("Connected with your account")
      case .appleAccount?: Text("Connected with your Apple Account")
      case .user(let name)?: Text("Connected as \(name)")
      case .notConnected?: Text("Not connected. Open a folder to connect.")
      case nil: Text("Connected")
      }
      Spacer()
      Button("Share Screen…") { model.shareServerScreen() }
      Button("Connect As…") { model.networkSignInShown = true }
    }
    .font(.callout)
    .padding(.horizontal, 10)
    .padding(.vertical, 5)
    .background(.bar)
    .sheet(isPresented: $model.networkSignInShown) {
      let guest: NetworkGuestAccess = model.networkConnection == .guest ? .unavailable : .offered
      NetworkSignInView(
        model: model, guest: guest, refused: nil, canUseAppleAccount: offersAppleAccount,
        asSheet: true)
    }
  }

  /// Connect As… offers the Apple Account where the server took it or would.
  private var offersAppleAccount: Bool {
    switch model.networkConnection {
    case .appleAccount?, .notConnected(canUseAppleAccount: true)?: return true
    default: return false
    }
  }
}
