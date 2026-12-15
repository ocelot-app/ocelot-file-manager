import SwiftUI

/// Sidebar rows of saved servers: tagged `ocelot-server://<id>`, so a
/// server's folder never lights up a local row of the same path.
extension RemoteServers {
  static let selectionPrefix = "ocelot-server://"

  /// The row of the saved server holding `url`, nil when none does.
  func selectionID(for url: URL) -> String? {
    server(holding: url).map { Self.selectionPrefix + $0.id.uuidString }
  }

  /// The server's top folder behind a row id of the Servers section.
  func url(forSelectionID id: String) -> URL? {
    guard id.hasPrefix(Self.selectionPrefix),
      let uuid = UUID(uuidString: String(id.dropFirst(Self.selectionPrefix.count)))
    else { return nil }
    return servers.first { $0.id == uuid }?.rootURL
  }
}

/// The saved servers inside Network: one row each, its menu to open, edit
/// or remove it.
struct RemoteServerRows: View {
  let servers: RemoteServers
  let pane: PaneModel
  @Environment(\.sidebarListSize) private var size
  @State private var editing: RemoteServer?

  var body: some View {
    ForEach(servers.servers) { server in
      Label {
        Text(server.displayName)
      } icon: {
        SidebarSymbol(
          name: server.kind == .s3 ? "externaldrive.connected.to.line.below" : "server.rack",
          tint: .network)
      }
      .font(.system(size: size.fontSize))
      .padding(.vertical, size.sidebarRowPadding)
      .tag(RemoteServers.selectionPrefix + server.id.uuidString)
      .contextMenu {
        Button("Open") { if let root = server.rootURL { pane.navigate(to: root) } }
        Button("Open in New Tab") {
          if let root = server.rootURL { pane.window?.newTab(startingAt: root) }
        }
        Divider()
        Button("Edit Server…") { editing = server }
        Button("Remove Server") { Task { await servers.remove(server) } }
      }
    }
    .sheet(item: $editing) { server in
      AddServerView(
        servers: servers, pane: pane, kind: server.kind, existing: server,
        dismiss: { editing = nil }
      )
      .padding(20)
      .frame(width: 480)
    }
  }
}

/// Add or edit one server. The password goes to the Keychain, never to the
/// record; a plain-http address needs its own checkbox.
struct AddServerView: View {
  let servers: RemoteServers
  let pane: PaneModel
  let kind: RemoteServer.Kind
  let existing: RemoteServer?
  let dismiss: () -> Void

  @State private var name = ""
  @State private var address = ""
  @State private var user = ""
  @State private var secret = ""
  @State private var region = ""
  @State private var bucket = ""
  @State private var allowsInsecure = false
  /// A new server's id, fixed for the sheet: retries never mint a second one.
  @State private var draftID = UUID()
  @State private var saving = false
  @State private var error: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(existing == nil ? "Add \(kindTitle) Server" : "Edit \(kindTitle) Server").font(.headline)
      Grid(alignment: .leading, verticalSpacing: 8) {
        GridRow {
          Text("Name")
          TextField("Optional", text: $name)
        }
        switch kind {
        case .webdav:
          GridRow {
            Text("URL")
            TextField("https://cloud.example.com/remote.php/dav/files/me/", text: $address)
          }
          GridRow {
            Text("User")
            TextField("", text: $user)
          }
          GridRow {
            Text("Password")
            SecureField(existing == nil ? "" : "Unchanged", text: $secret)
          }
        case .s3:
          GridRow {
            Text("Endpoint")
            TextField(
              "Empty for the standard endpoint; https://… for a compatible server", text: $address)
          }
          GridRow {
            Text("Region")
            TextField("us-east-1", text: $region)
          }
          GridRow {
            Text("Bucket")
            TextField("Optional: the one bucket to show", text: $bucket)
          }
          GridRow {
            Text("Access key")
            TextField("", text: $user)
          }
          GridRow {
            Text("Secret key")
            SecureField(existing == nil ? "" : "Unchanged", text: $secret)
          }
        }
      }
      .textFieldStyle(.roundedBorder)
      if isPlainHTTP {
        Toggle(
          "Allow an unencrypted (http) connection — passwords travel in the clear",
          isOn: $allowsInsecure
        )
        .toggleStyle(.checkbox)
      }
      if let error { Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button(existing == nil ? "Add" : "Save") { Task { await save() } }
          .keyboardShortcut(.defaultAction)
          .disabled(saving || !canSave)
      }
    }
    .onAppear { fill() }
  }

  private var kindTitle: String { kind == .s3 ? "S3" : "WebDAV" }

  private var isPlainHTTP: Bool {
    address.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("http://")
  }

  private var canSave: Bool {
    switch kind {
    case .webdav:
      guard let url = URL(string: address.trimmingCharacters(in: .whitespaces)), url.host != nil,
        ["http", "https"].contains(url.scheme?.lowercased() ?? "")
      else { return false }
      return (!isPlainHTTP || allowsInsecure) && !user.isEmpty
        && (existing != nil || !secret.isEmpty)
    case .s3:
      let trimmed = address.trimmingCharacters(in: .whitespaces)
      if !trimmed.isEmpty {
        guard let url = URL(string: trimmed), url.host != nil,
          ["http", "https"].contains(url.scheme?.lowercased() ?? "")
        else { return false }
      }
      return (!isPlainHTTP || allowsInsecure) && !user.isEmpty
        && (existing != nil || !secret.isEmpty)
    }
  }

  private func fill() {
    guard let existing else { return }
    name = existing.name
    address = existing.address
    user = existing.user
    region = existing.region
    bucket = existing.bucket
    allowsInsecure = existing.allowsInsecure
  }

  private func save() async {
    saving = true
    defer { saving = false }
    // One id for every Save of a new server: a retry updates the same row and secret.
    var server = existing ?? RemoteServer(id: draftID, kind: kind, name: "", address: "", user: "")
    server.name = name.trimmingCharacters(in: .whitespaces)
    server.address = address.trimmingCharacters(in: .whitespaces)
    server.user = user.trimmingCharacters(in: .whitespaces)
    server.region = region.trimmingCharacters(in: .whitespaces)
    server.bucket = bucket.trimmingCharacters(in: .whitespaces).trimmingCharacters(
      in: CharacterSet(charactersIn: "/"))
    server.allowsInsecure = isPlainHTTP && allowsInsecure
    do {
      // empty keeps the saved one
      try await servers.save(server, secret: secret.isEmpty ? nil : secret)
      dismiss()
      if existing == nil, let root = server.rootURL { pane.navigate(to: root) }
    } catch {
      self.error = ErrorText.message(for: error)
    }
  }
}
