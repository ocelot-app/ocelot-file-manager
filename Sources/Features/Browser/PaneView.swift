import SwiftUI

/// Hosts the file list plus loading and error states for one pane.
struct PaneView: View {
  @Bindable var model: PaneModel
  @Environment(CommandRegistry.self) private var registry
  @Environment(DiskAccessMonitor.self) private var diskAccess: DiskAccessMonitor?
  @Environment(\.layoutDirection) private var layoutDirection
  @State private var showSpinner = false
  @State private var dropTargeted = false

  var body: some View {
    VStack(spacing: 0) {
      if model.showsSearchResults {
        SearchFilterBar(pane: model)
        Divider()
      }
      if let attachment = model.attachment {
        attachment.bar(for: model)
        Divider()
      }
      if model.isNetworkServerView, model.loadError == nil {
        NetworkServerBar(model: model)
        Divider()
      }
      browser
        // A click on an item that is already selected changes no selection, yet
        // it is a choice in this pane. One rule for every view mode, seen
        // without a gesture, which would swallow clicks in lists.
        .background {
          LocalEventMonitor(mask: .leftMouseDown) { event, view in
            if view.bounds.contains(view.convert(event.locationInWindow, from: nil)) {
              model.window?.propertiesFollowPane()
            }
            return event
          }
        }
      Divider()
      statusBar
      OperationStatusBar(center: model.operations)
    }
  }

  /// "N items · M selected · X free": the status bar.
  private var statusBar: some View {
    HStack(spacing: 6) {
      if PlaceURL.place(of: model.currentURL) != .airDrop {  // a drop zone lists nothing
        Text(
          model.showsSearchResults ? "\(model.items.count) results" : "\(model.items.count) items")
      }
      if !model.selection.isEmpty {
        Text("·")
        Text("\(model.selection.count) selected")
      }
      if model.isVolumeRoot, let free = model.freeSpace {  // only when viewing a disk itself
        Text("·")
        Text("\(Formatters.fileSize.string(fromByteCount: free)) available")
      }
      Spacer()
      if let progress = model.localCopyProgress {
        ProgressView(value: progress.fraction).frame(width: 90).controlSize(.small)
        switch progress.activity {
        case .extracting: Text("Extracting…")
        case .downloading: Text("Downloading…")
        }
      } else if model.isRemote {
        Label(RemoteURL.host(of: model.currentURL), systemImage: "server.rack")
          .help(
            model.renamesAndDeletesItems
              ? "A folder on a server: listed every few seconds, files are downloaded when opened. Deleting is permanent."
              : "A folder on a server: listed every few seconds, files are downloaded when opened."
          )
      } else if model.isInsideArchive {
        Label("Read-only archive", systemImage: "lock")
          .help(
            "Contents of an archive: browse, preview, copy out, extract. A file you open and change in another app can go back into the archive."
          )
      }
      if model.isSlowVolume {
        Label("Slow server", systemImage: "wifi.exclamationmark")
          .foregroundStyle(.orange)
          .help(
            "The server is taking long to answer. Ocelot keeps the app responsive and polls the folder every few seconds."
          )
      } else if model.isNetworkVolume, !model.isRemote {  // a server has its own label
        Image(systemName: "network")
          .help("Network volume: Ocelot checks the folder for changes.")
      }
    }
    .font(.caption)
    .foregroundStyle(.secondary)
    .monospacedDigit()
    .padding(.horizontal, 10)
    .padding(.vertical, 3)
    .background(.bar)
  }

  @ViewBuilder
  private var browser: some View {
    if PlaceURL.place(of: model.currentURL) == .airDrop {
      AirDropView(model: model)
    } else {
      listingBrowser
    }
  }

  private var listingBrowser: some View {
    ZStack {
      content
        .opacity(model.loadError == nil ? 1 : 0)
        // Drop anywhere in the pane = into the current folder (folder cells take precedence).
        .transferDrop(into: model.listingDropDestination, pane: model, targeted: $dropTargeted)
        .overlay {
          Rectangle()
            .strokeBorder(Color.accentColor, lineWidth: 3)
            .opacity(dropTargeted ? 1 : 0)
            .allowsHitTesting(false)
        }

      if let error = model.loadError {
        errorState(error)
      }

      if showSpinner {
        VStack(spacing: 12) {
          ProgressView()
            .controlSize(.large)
          if model.isInsideArchive {
            Text("Reading the archive…")
          } else if model.isSlowVolume {
            if let name = model.networkVolumeName {
              Text("Waiting for “\(NameDirection.isolated(name))”…")
            } else {
              Text("Waiting for the server…")
            }
            if model.volumeToDisconnect != nil {
              Text("Still trying. The rest of Ocelot stays usable; you can go back or disconnect.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 260)
              Button("Disconnect") { model.disconnectCurrentVolume() }
            }
          }
        }
        .padding(24)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
      }
    }
    // Menu commands target this pane while keyboard focus is inside it. The
    // scene-level fallback (ContentView) points at the tab's active pane.
    .focusedValue(\.activePane, model)
    // Pane keys (PaneKeyMap): ⌘←→↑ second shortcuts for Back/Forward/Up (a
    // menu item carries one), ⌘↓ open, Backspace/Delete trash (Shift =
    // permanent; nothing selected = Back), Space, Return, F2, Escape, Home/End.
    .onKeyPress(keys: [
      .leftArrow, .rightArrow, .upArrow, .downArrow, .delete, .deleteForward, .space, .return,
      .escape, .f2, .home, .end,
    ]) { press in
      guard
        let key = Self.paneKey(press.key)?.inReadingOrder(
          rightToLeft: layoutDirection == .rightToLeft)
      else {
        return .ignored
      }
      let handled = model.handle(
        key, command: press.modifiers.contains(.command), shift: press.modifiers.contains(.shift),
        registry: registry)
      return handled ? .handled : .ignored
    }
    .modifier(QuickLookHost(model: model))
    .modifier(PaneDialogs(model: model))
    .task(id: model.isLoading) {
      if model.isLoading {
        try? await Task.sleep(for: Timing.spinnerDelay)
        if !Task.isCancelled && model.isLoading { showSpinner = true }
      } else {
        showSpinner = false
      }
    }
  }

  @ViewBuilder
  private var content: some View {
    if model.showsGroupedResults {
      GroupedResultsView(pane: model)
    } else {
      modeContent
    }
  }

  @ViewBuilder
  private var modeContent: some View {
    switch model.viewMode {
    case .list:
      FileListView(model: model)
    case .gridSmall, .gridMedium, .gridLarge:
      FileGridView(model: model)
    case .gallery:
      GalleryView(model: model)
    }
  }

  @ViewBuilder
  private func errorState(_ error: PaneModel.LoadError) -> some View {
    switch error {
    case .noPermission(let text):
      ContentUnavailableView {
        Label("No Access", systemImage: "lock.folder")
      } description: {
        Text(text)
      } actions: {
        Button("Go Up") { model.goUp() }
          .disabled(!model.canGoUp)
        Button("Retry") { model.reload() }
      }
    case .privacyDenied:
      ContentUnavailableView {
        Label("No Access", systemImage: "lock.folder")
      } description: {
        Text(
          "macOS denied access to this folder. Allow Ocelot under Privacy & Security ▸ Files and Folders, then retry."
        )
      } actions: {
        Button("Open System Settings") { WorkspaceService.openFilesAndFoldersSettings() }
        if diskAccess?.hasFullDiskAccess == false {
          GrantAccessButton()
        }
        Button("Retry") { model.reload() }
          .keyboardShortcut(.defaultAction)
      }
    case .notFound:
      ContentUnavailableView {
        Label("Folder Not Found", systemImage: "questionmark.folder")
      } description: {
        Text(error.message)
      } actions: {
        Button("Go Up") { model.goUp() }
          .disabled(!model.canGoUp)
        Button("Retry") { model.reload() }
      }
    case .serverNotResponding:
      ContentUnavailableView {
        Label("Server Not Responding", systemImage: "wifi.exclamationmark")
      } description: {
        if model.volumeToDisconnect == nil {
          Text("The server did not answer in time.")
        } else {
          Text(error.message)
        }
      } actions: {
        Button("Retry") { model.reload() }
          .keyboardShortcut(.defaultAction)
        if model.volumeToDisconnect != nil {
          Button("Disconnect") { model.disconnectCurrentVolume() }
        }
        Button("Go Back") { model.goBack() }
          .disabled(!model.canGoBack)
      }
    case .signInRequired(let guest, let refused, let canUseAppleAccount):
      NetworkSignInView(
        model: model, guest: guest, refused: refused, canUseAppleAccount: canUseAppleAccount)
    case .noProvider, .unsupported:
      ContentUnavailableView {
        Label("Cannot Show Folder", systemImage: "exclamationmark.triangle")
      } description: {
        Text(error.message)
      } actions: {
        Button("Go Back") { model.goBack() }
          .disabled(!model.canGoBack)
      }
    case .other:
      ContentUnavailableView {
        Label("Cannot Show Folder", systemImage: "exclamationmark.triangle")
      } description: {
        Text(error.message)
      } actions: {
        Button("Retry") { model.reload() }
          .keyboardShortcut(.defaultAction)
      }
    }
  }
}

extension PaneView {
  static func paneKey(_ key: KeyEquivalent) -> PaneKey? {
    switch key {
    case .space: return .space
    case .return: return .returnKey
    case .delete: return .backspace
    case .deleteForward: return .forwardDelete
    case .escape: return .escape
    case .f2: return .f2
    case .home: return .home
    case .end: return .end
    case .leftArrow: return .left
    case .rightArrow: return .right
    case .upArrow: return .up
    case .downArrow: return .down
    default: return nil
    }
  }
}
