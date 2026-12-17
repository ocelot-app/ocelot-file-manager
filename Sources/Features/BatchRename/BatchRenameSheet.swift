import SwiftUI

/// Rename with several items selected: one rule, the preview of every new
/// name, Rename only while every row can be used.
struct BatchRenameSheet: View {
  @Bindable var model: BatchRenameModel
  /// The pane: it asks about locked items over this sheet.
  let pane: PaneModel
  let rename: () -> Void
  let cancel: () -> Void

  /// The guide's Batch Rename section, which explains patterns and `$1`.
  private static let regularExpressionGuide = AppIdentity.guideURL(
    page: "files", section: "batch-rename")
  /// Wide enough for two long names side by side; tall enough for a dozen rows.
  private static let size = CGSize(width: 640, height: 540)

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Rename \(model.items.count) Items").font(.headline)
      Picker("Mode", selection: $model.mode) {
        ForEach(BatchRenameModel.Mode.allCases) { mode in
          modeLabel(mode).tag(mode)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      controls
        .frame(minHeight: 96, alignment: .top)
      BatchRenamePreview(plan: model.plan)
      footer
    }
    .padding(20)
    .frame(width: Self.size.width, height: Self.size.height)
    .permissionPrompts(pane, overBatchRename: true)
  }

  @ViewBuilder private var controls: some View {
    switch model.mode {
    case .replaceText: replaceControls
    case .addText: addControls
    case .format: formatControls
    case .changeCase: caseControls
    }
  }

  private var replaceControls: some View {
    Grid(alignment: .leading, verticalSpacing: 8) {
      GridRow {
        Text("Find:").gridColumnAlignment(.trailing)
        VStack(alignment: .leading, spacing: 2) {
          TextField("Find", text: $model.find).labelsHidden()
          if let error = model.patternError {
            Text(error).font(.caption).foregroundStyle(.red)
          }
        }
      }
      GridRow {
        Text("Replace with:")
        TextField("Replace with", text: $model.replacement).labelsHidden()
      }
      GridRow {
        Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
        HStack(spacing: 6) {
          Toggle("Regular expression", isOn: $model.isRegularExpression)
          if let guide = Self.regularExpressionGuide {
            Link(destination: guide) {
              Image(systemName: "info.circle").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Regular expressions in Batch Rename: the user guide")
            .accessibilityLabel(Text("Regular expressions: the user guide"))
          }
        }
      }
    }
  }

  private var addControls: some View {
    Grid(alignment: .leading, verticalSpacing: 8) {
      GridRow {
        Text("Text:").gridColumnAlignment(.trailing)
        TextField("Text", text: $model.addedText).labelsHidden()
      }
      GridRow {
        Text("Where:")
        positionPicker($model.addPosition)
      }
    }
  }

  private var formatControls: some View {
    Grid(alignment: .leading, verticalSpacing: 8) {
      GridRow {
        Text("Format:").gridColumnAlignment(.trailing)
        Picker("Format", selection: $model.formatStyle) {
          Text("Name and Index").tag(BatchRenameFormatStyle.nameAndIndex)
          Text("Name and Counter").tag(BatchRenameFormatStyle.nameAndCounter)
          Text("Name and Date").tag(BatchRenameFormatStyle.nameAndDate)
        }
        .labelsHidden().fixedSize()
      }
      GridRow {
        Text("Custom format:")
        TextField("Empty: the current name", text: $model.formatText).labelsHidden()
      }
      GridRow {
        Text("Where:")
        HStack(spacing: 16) {
          positionPicker($model.formatPosition)
          if model.formatStyle != .nameAndDate {
            Text("Start numbers at:")
            TextField("Start numbers at", value: $model.startNumber, format: .number)
              .labelsHidden().frame(width: 80)
          }
        }
      }
    }
  }

  private var caseControls: some View {
    Picker("Change to", selection: $model.letterCase) {
      Text("UPPERCASE").tag(BatchRenameCase.uppercase)
      Text("lowercase").tag(BatchRenameCase.lowercase)
      Text("Title Case").tag(BatchRenameCase.titleCase)
    }
    .pickerStyle(.radioGroup)
  }

  private func positionPicker(_ selection: Binding<BatchRenamePosition>) -> some View {
    Picker("Where", selection: selection) {
      Text("After Name").tag(BatchRenamePosition.afterName)
      Text("Before Name").tag(BatchRenamePosition.beforeName)
    }
    .labelsHidden().fixedSize()
  }

  private func modeLabel(_ mode: BatchRenameModel.Mode) -> Text {
    switch mode {
    case .replaceText: return Text("Replace Text")
    case .addText: return Text("Add Text")
    case .format: return Text("Format")
    case .changeCase: return Text("Change Case")
    }
  }

  private var footer: some View {
    HStack {
      Text(model.summary)
        .foregroundStyle(
          model.plan.issueCount > 0 || model.plan.ruleError != nil ? .red : .secondary
        )
        .lineLimit(2)
      if model.showsProgress {
        ProgressView().controlSize(.small)
      }
      Spacer()
      Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
      Button("Rename", action: rename)
        .keyboardShortcut(.defaultAction)
        .disabled(!model.canRename)
    }
  }
}

/// Every item "old → new": unchanged rows dimmed, unusable ones red with the reason.
private struct BatchRenamePreview: View {
  let plan: BatchRenamePlan

  var body: some View {
    List(plan.rows.indices, id: \.self) { index in
      row(plan.rows[index])
    }
    .listStyle(.bordered(alternatesRowBackgrounds: true))
  }

  private func row(_ row: BatchRenameRow) -> some View {
    HStack(spacing: 8) {
      Text(NameDirection.plain(row.item.name))
        .lineLimit(1).truncationMode(.middle)
        .frame(maxWidth: .infinity, alignment: .leading)
      Image(systemName: "arrow.forward").foregroundStyle(.secondary)
      VStack(alignment: .leading, spacing: 1) {
        Text(row.newName).lineLimit(1).truncationMode(.middle)
        if let issue = row.issue {
          Text(issue.message).font(.caption)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .foregroundStyle(row.issue == nil ? Color.primary : Color.red)
    }
    .opacity(row.isChanged ? 1 : 0.5)
  }
}
