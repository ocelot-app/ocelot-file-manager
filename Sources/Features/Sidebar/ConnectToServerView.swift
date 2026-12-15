import SwiftUI

/// ⌘K sheet: a system mount (address, nearby and recent servers, Connect)
/// or one of Ocelot's own clients — WebDAV, S3 — saved in the sidebar.
/// Mounting is asynchronous; the new volume
/// appears in the sidebar via the volume observer and the pane navigates to
/// the first mount point.
struct ConnectToServerView: View {
  let pane: PaneModel
  @Environment(\.dismiss) private var dismiss
  @Environment(RemoteServers.self) private var servers
  @State private var kind = Kind.mount

  enum Kind: Hashable {
    case mount
    case server(RemoteServer.Kind)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Connect to Server").font(.headline)
      Picker("Kind", selection: $kind) {
        Text("Mount").tag(Kind.mount)
        Text("WebDAV").tag(Kind.server(.webdav))
        Text("S3").tag(Kind.server(.s3))
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      switch kind {
      case .mount:
        SystemMountView(pane: pane, dismiss: { dismiss() })
      case .server(let serverKind):
        AddServerView(
          servers: servers, pane: pane, kind: serverKind, existing: nil, dismiss: { dismiss() }
        )
        .id(serverKind)  // a fresh form per kind
      }
    }
    .padding(20)
    .frame(width: 480)
  }
}

/// The macOS mount: SMB, AFP, NFS, FTP and WebDAV through NetFS.
private struct SystemMountView: View {
  let pane: PaneModel
  let dismiss: () -> Void
  @State private var address = ""
  @State private var recent = NetworkMountService.recentServers
  @State private var connecting = false
  @State private var error: String?
  @State private var bonjour = BonjourBrowser()

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      TextField("smb://server/share", text: $address)
        .textFieldStyle(.roundedBorder)
        .onSubmit(connect)
      List {
        Section("Nearby") {
          if let problem = bonjour.problem {
            Text(problem).font(.caption).foregroundStyle(.secondary)
          } else if fileServers.isEmpty {
            HStack(spacing: 6) {
              if bonjour.isBrowsing { ProgressView().controlSize(.small) }
              Text("Looking for file servers on the local network…")
            }
            .font(.caption).foregroundStyle(.secondary)
          }
          ForEach(fileServers) { server in
            row(
              symbol: server.symbol, title: server.name, subtitle: server.url?.absoluteString ?? "",
              address: server.url?.absoluteString ?? "", removable: nil)
          }
        }
        if !recent.isEmpty {
          Section("Recent Servers") {
            ForEach(recent, id: \.self) { server in
              row(symbol: "clock.arrow.circlepath", title: server, subtitle: nil, address: server) {
                NetworkMountService.forget(server)
                recent = NetworkMountService.recentServers
              }
            }
          }
        }
      }
      .frame(height: 200)
      Text(
        "SMB, AFP, NFS, FTP and WebDAV (http/https) are supported, and vnc:// opens a Mac’s screen. macOS asks for credentials and lets you pick a share when needed."
      )
      .font(.caption).foregroundStyle(.secondary)
      if let error { Text(error).font(.callout).foregroundStyle(.red) }
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button(connecting ? "Connecting…" : "Connect", action: connect)
          .keyboardShortcut(.defaultAction)
          .disabled(connecting || NetworkMountService.url(fromTyped: address) == nil)
      }
    }
    .onAppear { bonjour.start() }
    .onDisappear { bonjour.stop() }
  }

  /// A Mac that only shares its screen has no share to mount (it is in the sidebar's Network).
  private var fileServers: [BonjourBrowser.Server] { bonjour.servers.filter { !$0.isScreenOnly } }

  /// Click fills the address; double-click connects. A plain List, not a
  /// Table: tap gestures are safe here, only Table rows lose clicks to them.
  private func row(
    symbol: String, title: String, subtitle: String?, address target: String,
    removable: (() -> Void)?
  ) -> some View {
    HStack {
      Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18)
      VStack(alignment: .leading, spacing: 1) {
        Text(title).lineLimit(1).truncationMode(.middle)
        if let subtitle, !subtitle.isEmpty, subtitle != title {
          Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(
            .middle)
        }
      }
      Spacer()
      if let removable {
        Button(action: removable) {
          Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
        .help("Forget")
      }
    }
    .contentShape(Rectangle())
    .onTapGesture(count: 2) {
      address = target
      connect()
    }
    .onTapGesture { address = target }
  }

  private func connect() {
    switch NetworkMountService.route(fromTyped: address) {
    case .mount(let url):
      // A server without a share (smb://host) opens as its list of shares in
      // the pane, not as the system's share chooser.
      if let place = PaneModel.serverPlace(for: url) {
        NetworkMountService.remember(url)
        pane.navigate(to: place)
        dismiss()
      } else {
        mount(url)
      }
    case .shareScreen(let url):
      if ScreenSharingService.open(url) {
        dismiss()
      } else {
        error = ScreenSharingService.failure(host: url.host() ?? address)
      }
    case nil:
      error = NetworkMountService.MountError.invalidAddress.localizedDescription
    }
  }

  private func mount(_ url: URL) {
    connecting = true
    error = nil
    NetworkMountService.mount(url) { result in
      connecting = false
      switch result {
      case .success(let mountpoints):
        NetworkMountService.remember(url)
        // The pane must classify the new mount as network BEFORE its first load
        // (timeout path, polling instead of a watcher); the cache may be 2 s stale.
        MountTable.shared.refresh()
        NotificationCenter.default.post(name: AppLifecycle.volumesDidChange, object: nil)
        if let first = mountpoints.first { pane.navigate(to: first) }
        dismiss()
      case .failure(let failure):
        if failure.isReportable { error = failure.localizedDescription }
      }
    }
  }
}
