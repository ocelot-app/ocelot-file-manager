import SwiftUI
import UniformTypeIdentifiers

/// Settings ▸ Plugins: install state, permissions (consent on enable), status, logs.
struct PluginsSettingsView: View {
  @Environment(PluginCatalog.self) private var catalog
  @State private var logPlugin: PluginRecord?
  @State private var selfTestPresented = false
  @State private var importerPresented = false
  @State private var isPreparing = false
  @State private var pending: PluginCatalog.PendingInstall?
  @State private var installError: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if catalog.plugins.isEmpty {
        ContentUnavailableView {
          Label("No Plugins", systemImage: "puzzlepiece.extension")
        } description: {
          Text(
            "Double-click a .ocelotplugin file, or choose Install Plugin… and pick a plugin, its folder or a zip."
          )
        }
        .frame(height: 180)
      } else {
        List {
          ForEach(catalog.plugins) { plugin in
            PluginRow(plugin: plugin, catalog: catalog) { logPlugin = plugin }
          }
        }
        .frame(minHeight: 220)
      }
      if !catalog.catalogLog.isEmpty {
        SkippedPluginsNote(lines: catalog.catalogLog)
      }
      HStack {
        Button("Install Plugin…") { importerPresented = true }
          .disabled(isPreparing)
        Button("Reveal Plugins Folder") {
          WorkspaceService.revealInFinder([catalog.pluginsDirectory])
        }
        Button("Reload All") { catalog.reloadAll() }
        #if DEBUG
          Button("Sandbox Self-Test…") { selfTestPresented = true }
            .help(
              "Debug builds only: runs every Seatbelt rule against a live process, the way a plugin's tool would run."
            )
        #endif
        Spacer()
        Text("Enabling a plugin grants it the permissions listed next to it.")
          .font(.caption).foregroundStyle(.secondary)
      }
    }
    .sheet(item: $logPlugin) { plugin in
      PluginLogSheet(plugin: plugin)
    }
    .fileImporter(
      isPresented: $importerPresented,
      allowedContentTypes: [UTType(exportedAs: PluginPackage.typeIdentifier), .folder, .zip]
    ) { result in
      switch result {
      case .success(let url): prepare(url)
      case .failure(let error): installError = error.localizedDescription
      }
    }
    .sheet(item: $pending) { pending in
      PluginInstallSheet(pending: pending, install: install, cancel: cancelInstall)
    }
    .alert(
      "Could Not Install the Plugin",
      isPresented: Binding(get: { installError != nil }, set: { if !$0 { installError = nil } }),
      presenting: installError
    ) { _ in
      Button("OK") {}
    } message: { message in
      Text(message)
    }
    // Packages double-clicked in Finder, before Settings opened or while it was open.
    .onAppear { takeNextRequest() }
    .onChange(of: catalog.installRequests) { takeNextRequest() }
    .onChange(of: installError) { takeNextRequest() }
    #if DEBUG
      .sheet(isPresented: $selfTestPresented) {
        SandboxSelfTestSheet(catalog: catalog)
      }
    #endif
  }
}

extension PluginsSettingsView {
  /// One install at a time: the next package waits until the sheet, or the
  /// error about the last one, is gone.
  private func takeNextRequest() {
    guard !isPreparing, pending == nil, installError == nil,
      let next = catalog.takeInstallRequest()
    else { return }
    prepare(next)
  }

  /// The open panel's URL carries the access to the picked item (needed
  /// once the app is sandboxed); it is held while the plugin is staged.
  private func prepare(_ url: URL) {
    isPreparing = true
    Task {
      let scoped = url.startAccessingSecurityScopedResource()
      do {
        pending = try await catalog.prepareInstall(from: url)
      } catch {
        installError = error.localizedDescription
      }
      if scoped { url.stopAccessingSecurityScopedResource() }
      isPreparing = false
    }
  }

  private func install() {
    pending = nil
    Task {
      do {
        try await catalog.confirmInstall()
      } catch {
        installError = error.localizedDescription
      }
      takeNextRequest()
    }
  }

  private func cancelInstall() {
    pending = nil
    catalog.cancelInstall()
    takeNextRequest()
  }
}

/// What the last scan could not load: a skipped folder has no row to show its reason.
private struct SkippedPluginsNote: View {
  let lines: [String]

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Label("Not loaded", systemImage: "exclamationmark.triangle")
        .font(.callout.weight(.semibold))
      // The catalog keeps each line once, so a line is its own id.
      ForEach(lines, id: \.self) { line in
        Text(line)
          .font(.caption.monospaced())
          .foregroundStyle(.secondary)
          .textSelection(.enabled)
      }
    }
  }
}

#if DEBUG
  /// Settings ▸ Plugins ▸ Sandbox Self-Test (debug builds): the Seatbelt rules
  /// checked on this Mac with the app's own TCC grants, interactive probes included.
  private struct SandboxSelfTestSheet: View {
    let catalog: PluginCatalog
    @Environment(\.dismiss) private var dismiss
    @State private var outcomes: [SandboxSelfTest.Outcome]?

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        Text("Sandbox Self-Test").font(.headline)
        Text(
          "Each line ran a shell snippet under the plugin sandbox. Red means a rule did not hold on this machine."
        )
        .font(.caption).foregroundStyle(.secondary)
        if let outcomes {
          List(outcomes) { outcome in
            HStack(alignment: .top, spacing: 8) {
              mark(outcome)
              VStack(alignment: .leading, spacing: 2) {
                Text(outcome.name)
                Text(outcome.detail).font(.caption.monospaced()).foregroundStyle(.secondary)
                  .textSelection(.enabled)
              }
            }
          }
          .frame(minHeight: 360)
        } else {
          ProgressView("Running probes…").frame(maxWidth: .infinity, minHeight: 360)
        }
        HStack {
          Spacer()
          Button("Close") { dismiss() }.keyboardShortcut(.defaultAction)
        }
      }
      .padding(16)
      .frame(width: 640)
      .task {
        var configuration = SandboxSelfTest.Configuration(
          dataRoot: PluginSeatbelt.dataRoot(
            besidePluginFolder: catalog.pluginsDirectory.appendingPathComponent("x")),
          temporaryRoot: PluginSeatbelt.defaultTemporaryRoot)
        configuration.hostBundleID = Bundle.main.bundleIdentifier
        configuration.includeInteractive = true
        outcomes = await Task.detached(priority: .userInitiated) {
          SandboxSelfTest.run(configuration)
        }.value
      }
    }

    @ViewBuilder
    private func mark(_ outcome: SandboxSelfTest.Outcome) -> some View {
      switch outcome.passed {
      case true?: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
      case false?: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
      case nil:
        Image(systemName: outcome.expectation == .informational ? "info.circle" : "minus.circle")
          .foregroundStyle(.secondary)
      }
    }
  }
#endif

private struct PluginRow: View {
  let plugin: PluginRecord
  let catalog: PluginCatalog
  let showLog: () -> Void

  var body: some View {
    HStack(alignment: .top, spacing: 12) {
      Toggle(
        "", isOn: Binding(get: { plugin.isEnabled }, set: { catalog.setEnabled(plugin.id, $0) })
      )
      .labelsHidden()
      .disabled(isIncompatible)
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 6) {
          Text(plugin.manifest.name).font(.headline)
          Text("v\(plugin.manifest.version) · \(plugin.manifest.runtime.rawValue)").font(.caption)
            .foregroundStyle(.secondary)
          Spacer()
          statusBadge
          Button("Log") { showLog() }.controlSize(.small)
        }
        if plugin.manifest.permissions.isEmpty {
          Text("No permissions requested").font(.caption).foregroundStyle(.secondary)
        } else {
          HStack(spacing: 4) {
            ForEach(plugin.manifest.permissions, id: \.self) { permission in
              PermissionCapsule(wire: permission)
            }
          }
        }
        reconsentNote
        Text("\(plugin.manifest.commands.count) command(s) · \(plugin.folderURL.lastPathComponent)")
          .font(.caption2).foregroundStyle(.tertiary)
      }
    }
    .padding(.vertical, 4)
  }

  @ViewBuilder
  private var reconsentNote: some View {
    Group {
      switch plugin.reconsent {
      case .filesChanged:
        Text("Its files changed since you turned it on. Turn it on again to allow the new files.")
      case .permissionsChanged:
        Text("Its permissions changed since you turned it on. Turn it on again to allow them.")
      case nil:
        EmptyView()
      }
    }
    .font(.caption).foregroundStyle(.orange)
  }

  private var isIncompatible: Bool {
    if case .incompatible = plugin.status { return true }
    return false
  }

  @ViewBuilder
  private var statusBadge: some View {
    switch plugin.status {
    case .ok:
      Label(
        plugin.isEnabled ? "On" : "Off",
        systemImage: plugin.isEnabled ? "checkmark.circle.fill" : "circle"
      )
      .font(.caption).foregroundStyle(plugin.isEnabled ? .green : .secondary)
    case .unresponsive:
      Label("Unresponsive", systemImage: "exclamationmark.triangle.fill").font(.caption)
        .foregroundStyle(.orange)
    case .autoDisabled:
      Label("Disabled after errors", systemImage: "xmark.octagon.fill").font(.caption)
        .foregroundStyle(.red)
    case .incompatible(let reason):
      Label("Incompatible", systemImage: "nosign").font(.caption).foregroundStyle(.red).help(reason)
    }
  }
}

private struct PluginLogSheet: View {
  let plugin: PluginRecord
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("\(plugin.manifest.name) — log").font(.headline)
      ScrollView {
        Text(
          plugin.log.isEmpty
            ? String(localized: "No log entries yet.") : plugin.log.joined(separator: "\n")
        )
        .font(.system(.caption, design: .monospaced))
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(minHeight: 240)
      .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
      HStack {
        Spacer()
        Button("Close") { dismiss() }.keyboardShortcut(.defaultAction)
      }
    }
    .padding(16)
    .frame(width: 560)
  }
}

/// One permission as the user consents to it: the manifest string, a plain
/// explanation on hover, and a mark on tools that run any program.
struct PermissionCapsule: View {
  let wire: String

  private var permission: Permission? { Permission(string: wire) }

  private var runsAnything: Bool {
    if case .processSpawn(let tool)? = permission {
      return Permission.generalPurposeTools.contains(tool)
    }
    return false
  }

  var body: some View {
    HStack(spacing: 3) {
      if runsAnything {
        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
      }
      Text(wire)
    }
    .font(.caption2.monospaced())
    .padding(.horizontal, 6).padding(.vertical, 2)
    .background(Color.primary.opacity(0.08), in: Capsule())
    .help(permission?.summary ?? String(localized: "Unknown permission"))
  }
}
