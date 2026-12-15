import SwiftUI

/// Settings ▸ General: Ocelot's own switch for AI assistants, and what to
/// paste into an assistant's MCP settings so it can start `ocelot-mcp`, the
/// helper inside the app bundle.
struct AIAssistantSettingsRow: View {
  @Environment(AIAssistantAccess.self) private var access
  /// Nil in a build without the helper (tests, a damaged copy).
  private let helperPath = Bundle.main.url(forAuxiliaryExecutable: MCPClientConfig.helperName)?
    .path
  /// The user guide's section on AI assistants.
  static let guide = AppIdentity.guideURL(page: "automation", section: "ai-assistants-mcp")
  /// A caption sits close under its control, as in the rest of Settings.
  private static let captionSpacing: CGFloat = 4

  /// A section of its own, as the other integrations: the switch, the setup
  /// buttons, the macOS permission list, each a row with its own divider.
  var body: some View {
    Section {
      switchRow
      setupRow
      LabeledContent("Permissions:") {
        Button("Open Automation Settings…") { WorkspaceService.openAutomationSettings() }
      }
      .help("System Settings ▸ Privacy & Security ▸ Automation: which apps may control Ocelot")
    } header: {
      Text("AI assistants (MCP)")
    }
    .task { await access.load() }
  }

  private var switchRow: some View {
    VStack(alignment: .leading, spacing: Self.captionSpacing) {
      Toggle(isOn: Binding(get: { access.isAllowed }, set: { access.setAllowed($0) })) {
        HStack(spacing: 6) {
          Text("Allow AI assistants to use Ocelot")
          guideLink
        }
      }
      Text(
        "An assistant that supports MCP can see what is selected, open folders and arrange tabs. It never reads or changes your files."
      )
      .font(.caption).foregroundStyle(.secondary)
      if let error = access.saveError {
        Text(error).font(.caption).foregroundStyle(.red)
      }
    }
  }

  private var setupRow: some View {
    VStack(alignment: .leading, spacing: Self.captionSpacing) {
      LabeledContent("Configuration:") {
        HStack {
          Button("Copy Configuration") {
            guard let helperPath else { return }
            PasteboardService.shared.copyString(MCPClientConfig.snippet(helperPath: helperPath))
            allowForSetup()
          }
          Button("Copy Path") {
            guard let helperPath else { return }
            PasteboardService.shared.copyString(helperPath)
            allowForSetup()
          }
        }
        .disabled(helperPath == nil)
      }
      Text(
        "Paste the configuration into the assistant’s MCP settings; copying it also turns the switch on. macOS asks once before an assistant may control Ocelot."
      )
      .font(.caption).foregroundStyle(.secondary)
    }
  }

  @ViewBuilder private var guideLink: some View {
    if let guide = Self.guide {
      Link(destination: guide) {
        Image(systemName: "info.circle").foregroundStyle(.secondary)
      }
      .buttonStyle(.plain)
      .help("AI assistants and MCP: the user guide")
      .accessibilityLabel(Text("AI assistants: the user guide"))
    }
  }

  /// Copying the helper's configuration is setting an assistant up: it
  /// would only fail until the switch is found, so it is turned on too.
  private func allowForSetup() {
    if !access.isAllowed { access.setAllowed(true) }
  }
}
