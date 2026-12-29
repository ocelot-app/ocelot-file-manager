import SwiftUI

/// Settings window (⌘,): General, Access & Startup, Plugins. The selected tab
/// is persisted so "Plugins Settings…" can open the window on its tab.
struct SettingsView: View {
  @AppStorage(AppSettings.Key.settingsTab) private var selectedTab = SettingsTab.general.rawValue

  enum SettingsTab: String { case general, sidebar, access, plugins, acknowledgements }

  var body: some View {
    TabView(selection: $selectedTab) {
      GeneralSettingsView()
        .tabItem { Label("General", systemImage: "gearshape") }
        .tag(SettingsTab.general.rawValue)
      SidebarSettingsView()
        .tabItem { Label("Sidebar", systemImage: "sidebar.leading") }
        .tag(SettingsTab.sidebar.rawValue)
      AccessSettingsView()
        .tabItem { Label("Access & Startup", systemImage: "lock.shield") }
        .tag(SettingsTab.access.rawValue)
      PluginsSettingsView()
        .tabItem { Label("Plugins", systemImage: "puzzlepiece.extension") }
        .tag(SettingsTab.plugins.rawValue)
      AcknowledgementsView()
        .tabItem { Label("Legal Notices", systemImage: "doc.text") }
        .tag(SettingsTab.acknowledgements.rawValue)
    }
    .frame(width: 560)
    .padding(20)
  }
}

private struct GeneralSettingsView: View {
  @AppStorage(AppSettings.Key.startupMode) private var startupMode = AppSettings.StartupMode
    .restoreSession.rawValue
  @AppStorage(AppSettings.Key.customStartPath) private var customStartPath = ""
  @AppStorage(AppSettings.Key.foldersFirst) private var foldersFirst = true
  @AppStorage(AppSettings.Key.showHidden) private var showHidden = false
  @AppStorage(AppSettings.Key.confirmTrash) private var confirmTrash = true
  @AppStorage(AppSettings.Key.archivesInTree) private var archivesInTree = true
  @AppStorage(AppSettings.Key.uploadsServerChanges) private var uploadsServerChanges = false
  /// nil until the user flips the switch: on, once there is Full Disk Access.
  @AppStorage(AppSettings.Key.backgroundFolderSizes) private var backgroundFolderSizes: Bool?
  @Environment(DiskAccessMonitor.self) private var diskAccess: DiskAccessMonitor?
  @AppStorage(AppSettings.Key.listSize) private var listSize = AppSettings.ListSize.medium.rawValue
  @AppStorage(AppSettings.Key.fileIcons) private var fileIcons = AppSettings.FileIconMode.mixed
    .rawValue
  @State private var choosingFolder = false
  @State private var confirmingReset = false
  @Environment(FolderViewSettings.self) private var folderViews

  /// Shows what the list does now. Without Full Disk Access it is off and
  /// cannot be flipped; the caption says why.
  private var folderSizesToggle: some View {
    let lacksAccess = diskAccess?.hasFullDiskAccess == false
    let isOn = Binding(
      get: {
        FolderSizeSwitch.isEnabled(
          userChoice: backgroundFolderSizes, hasFullDiskAccess: diskAccess?.hasFullDiskAccess)
      },
      set: { backgroundFolderSizes = $0 })
    return VStack(alignment: .leading, spacing: 2) {
      Toggle("Calculate folder sizes in the background", isOn: isOn)
        .disabled(diskAccess?.hasFullDiskAccess != true)
      Text("When off, a folder's size is calculated only while it is shown in Properties.")
        .font(.caption).foregroundStyle(.secondary)
      if lacksAccess {
        Text(
          "Off until Ocelot has Full Disk Access: without it, macOS asks about each protected folder the sizes reach."
        )
        .font(.caption).foregroundStyle(.secondary)
      }
    }
  }

  var body: some View {
    Form {
      Picker("Icon and text size:", selection: $listSize) {
        ForEach(AppSettings.ListSize.allCases, id: \.rawValue) { size in
          Text(size.title).tag(size.rawValue)
        }
      }
      .pickerStyle(.segmented)
      Picker("Open at launch:", selection: $startupMode) {
        ForEach(AppSettings.StartupMode.allCases, id: \.rawValue) { mode in
          Text(mode.title).tag(mode.rawValue)
        }
      }
      if startupMode == AppSettings.StartupMode.custom.rawValue {
        HStack {
          TextField("Folder", text: $customStartPath, prompt: Text("~/Projects"))
          Button("Choose…") { choosingFolder = true }
        }
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
          if case .success(let url) = result { customStartPath = url.path }
        }
      }
      VStack(alignment: .leading, spacing: 2) {
        Picker("File icons:", selection: $fileIcons) {
          ForEach(AppSettings.FileIconMode.allCases, id: \.rawValue) { mode in
            Text(mode.title).tag(mode.rawValue)
          }
        }
        .pickerStyle(.segmented)
        Text(
          "Mixed: source code, configs, logs and files no app opens get an icon by type, with the language's logo; documents and media keep their app's icon."
        )
        .font(.caption).foregroundStyle(.secondary)
      }
      Toggle("Keep folders on top when sorting", isOn: $foldersFirst)
      Toggle("Show hidden files (⌃⌘H)", isOn: $showHidden)
      Toggle("Ask before moving items to the Trash", isOn: $confirmTrash)
      Toggle("Show archives as folders in the sidebar tree", isOn: $archivesInTree)
        .help(
          "zip, tar, 7z and other archives appear in the tree and can be expanded. Double-click still enters them in the file list either way."
        )
      folderSizesToggle
      Toggle("Upload changes to server files without asking", isOn: $uploadsServerChanges)
        .help(
          "When a file opened from a server is saved, Ocelot asks before uploading it. With this on it uploads right away, and still asks when the file on the server was changed meanwhile."
        )
      LabeledContent("Folder views:") {
        Button("Reset All Folders…") { confirmingReset = true }
      }
      .help(
        "Every folder remembers its own view, sort and columns. This returns all of them to the standard list view."
      )
      Text("Changes apply to newly opened panes and tabs.")
        .font(.caption).foregroundStyle(.secondary)
      AIAssistantSettingsRow()
      #if OCELOT_SELF_UPDATE
        UpdateSettingsRow()
      #endif
    }
    .formStyle(.grouped)
    .alert("Reset every folder's view?", isPresented: $confirmingReset) {
      Button("Cancel", role: .cancel) {}
      Button("Reset All Folders") { folderViews.resetAllFolders() }
    } message: {
      Text(
        "All folders go back to the standard list view, sorted by name, with the standard columns.")
    }
  }
}

/// What Ocelot may reach and which role it plays: disk access, the default
/// file manager, the command-line tool.
private struct AccessSettingsView: View {
  @Environment(DiskAccessMonitor.self) private var diskAccess: DiskAccessMonitor?
  @State private var defaultStatus = DefaultFileManagerService.status()
  @State private var defaultError: String?
  @State private var applying = false
  @State private var commandLineTool = CommandLineToolModel()

  var body: some View {
    Form {
      Section {
        LabeledContent("Full Disk Access") {
          AccessStatus(granted: hasFullDiskAccess)
        }
        if !hasFullDiskAccess {
          GrantAccessButton()
          Text(
            "1. The Privacy & Security ▸ Full Disk Access pane opens.\n2. Turn Ocelot on (add it with + if it is not listed).\n3. Relaunch Ocelot. macOS offers no way to request this automatically."
          )
          .font(.caption).foregroundStyle(.secondary)
        }
      } header: {
        Text("Disk access")
      }
      Section {
        Toggle(
          "Make Ocelot the default file manager",
          isOn: Binding(
            get: { defaultStatus.isDefault },
            set: { on in
              applying = true
              DefaultFileManagerService.setDefault(on) { status, error in
                defaultStatus = status
                defaultError = error
                applying = false
              }
            })
        )
        .disabled(applying)
        Text(
          "“Show in Finder” requests (browsers, editors, Xcode…) open in Ocelot. Folders opened by other apps do too, if macOS allows it. Finder keeps the Desktop, its Dock icon and Dock folders, the Open and Save dialogs, and Spotlight’s “Show in Finder”."
        )
        .font(.caption).foregroundStyle(.secondary)
        if defaultStatus.finderKeepsFolders {
          Text("On this Mac, folders opened by other apps stay with Finder.")
            .font(.caption).foregroundStyle(.secondary)
        }
        if let defaultError { Text(defaultError).font(.caption).foregroundStyle(.red) }
      } header: {
        Text("Default file manager")
      }
      CommandLineToolSection(model: commandLineTool)
    }
    .formStyle(.grouped)
    .onAppear(perform: refresh)
    .onReceive(NotificationCenter.default.publisher(for: AppLifecycle.didBecomeActive)) { _ in
      refresh()
    }
  }

  private var hasFullDiskAccess: Bool { diskAccess?.hasFullDiskAccess == true }

  /// The access itself is probed by `DiskAccessMonitor` (off the main actor,
  /// also when the app becomes active); Settings asks it again when it appears.
  private func refresh() {
    defaultStatus = DefaultFileManagerService.status()
    Task { await diskAccess?.refresh() }
  }
}

/// `ocelot [path…]` in Terminal: install into ~/bin, or copy the script.
/// Ocelot never edits a shell profile; the PATH line is shown to copy.
private struct CommandLineToolSection: View {
  let model: CommandLineToolModel

  var body: some View {
    Section {
      LabeledContent("ocelot") {
        Text(statusText).foregroundStyle(.secondary)
      }
      HStack {
        Button(model.status == .installed ? "Reinstall" : "Install in ~/bin") {
          Task { await model.install() }
        }
        Button("Copy Script") { PasteboardService.shared.copyString(model.script) }
      }
      if let message = model.message { Text(message).font(.caption) }
      Text(
        "Opens folders in Ocelot and shows files selected in their folder: `ocelot ~/Projects`, `ocelot .`. If Terminal says “command not found”, add this line to ~/.zshrc:"
      )
      .font(.caption).foregroundStyle(.secondary)
      Text(verbatim: #"export PATH="$HOME/bin:$PATH""#)
        .font(.caption.monospaced())
        .textSelection(.enabled)
    } header: {
      Text("Command line tool")
    }
    .task { await model.refresh() }
  }

  private var statusText: String {
    switch model.status {
    case .installed: return String(localized: "Installed at \(model.displayPath)")
    case .outdated:
      return String(localized: "Installed by another Ocelot build; Install updates it")
    case .occupied: return String(localized: "\(model.displayPath) belongs to another program")
    case .notInstalled: return String(localized: "Not installed")
    }
  }
}

/// The third-party notices shipped in the app (ACKNOWLEDGEMENTS.md), as plain
/// text: licences must read exactly as written.
struct AcknowledgementsView: View {
  @State private var text = ""

  var body: some View {
    ScrollView {
      Text(verbatim: text)
        .font(.system(.callout, design: .monospaced))
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
    }
    .frame(height: 420)
    .task { text = await Self.load() }
  }

  static func load() async -> String {
    guard let url = Bundle.main.url(forResource: "ACKNOWLEDGEMENTS", withExtension: "md") else {
      NSLog("SettingsView: ACKNOWLEDGEMENTS.md is not in the bundle")
      return unavailable
    }
    let file = await Task.detached(priority: .utility) { () -> String? in
      do {
        return try String(contentsOf: url, encoding: .utf8)
      } catch {
        NSLog("SettingsView: the notices could not be read: %@", String(describing: error))
        return nil
      }
    }.value
    return file ?? unavailable
  }

  /// Shown instead of a blank page when the notices cannot be loaded.
  static var unavailable: String { String(localized: "The notices could not be loaded.") }
}
