import SwiftUI

/// Shown BEFORE execution when names clash: one item
/// at a time, the one already there next to the one arriving, with "newer"
/// and "larger" marked. Return keeps both (folders: merge), Escape stops the
/// whole operation; nothing has been touched until the last answer.
struct ConflictSheetView: View {
  let pending: PendingOperation
  @State private var walkthrough: ConflictWalkthrough
  @Environment(\.dismiss) private var dismiss

  init(pending: PendingOperation) {
    self.pending = pending
    _walkthrough = State(initialValue: ConflictWalkthrough(conflicts: pending.plan.conflicts))
  }

  private var plan: OperationPlan { pending.plan }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      if let conflict = walkthrough.current {
        header(conflict)
        HStack(alignment: .top, spacing: 12) {
          ConflictItemCard(
            title: existingTitle, url: conflict.destination, isFolder: conflict.existingIsDirectory,
            size: conflict.existingSize, date: conflict.existingModified,
            side: .existing, comparison: ConflictWalkthrough.comparison(conflict))
          ConflictItemCard(
            title: incomingTitle(conflict), url: conflict.source,
            isFolder: conflict.incomingIsDirectory,
            size: conflict.incomingSize, date: conflict.incomingModified,
            side: .incoming, comparison: ConflictWalkthrough.comparison(conflict))
        }
        if conflict.existingHoldsSource {
          Label(noReplaceReason(conflict), systemImage: "info.circle")
            .font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        if conflict.bothDirectories { mergePolicyPicker }
        if walkthrough.remaining > 0 {
          Toggle(
            "Do the same for the other \(walkthrough.remaining)", isOn: $walkthrough.applyToRest
          )
          .toggleStyle(.checkbox)
        }
        if ConflictWalkthrough.saysReplacedGoToTrash(conflict, in: plan) {
          Text("Replace moves the old item to the Trash. Undo brings it back.")
            .font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        buttons(conflict)
      }
    }
    .padding(20)
    // Room for Stop and four choices side by side in the longer languages (German, Russian).
    .frame(width: 560)
  }

  private func header(_ conflict: Conflict) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("“\(NameDirection.isolated(conflict.name))” already exists").font(.headline).lineLimit(2)
        .truncationMode(.middle)
      if walkthrough.conflicts.count > 1 {
        Text("Item \(walkthrough.position + 1) of \(walkthrough.conflicts.count)")
          .font(.callout).foregroundStyle(.secondary)
      }
      if walkthrough.position == 0, !plan.rejected.isEmpty {
        Label(
          "\(plan.rejected.count) other items cannot be transferred; they are listed at the end.",
          systemImage: "exclamationmark.triangle"
        )
        .font(.callout).foregroundStyle(.orange)
      }
    }
  }

  private var existingTitle: String {
    String(
      localized:
        "In “\(NameDirection.isolated(StandardLocations.displayName(for: plan.destination)))” now")
  }

  private func incomingTitle(_ conflict: Conflict) -> String {
    let from = StandardLocations.displayName(for: conflict.source.deletingLastPathComponent())
    return plan.kind == .copy
      ? String(localized: "Being copied from “\(NameDirection.isolated(from))”")
      : String(localized: "Being moved from “\(NameDirection.isolated(from))”")
  }

  /// Why there is no Replace: the Trash would take the arriving item along.
  private func noReplaceReason(_ conflict: Conflict) -> String {
    let name = NameDirection.isolated(conflict.name)
    return plan.kind == .copy
      ? String(localized: "“\(name)” can’t be replaced: the item being copied is inside it.")
      : String(localized: "“\(name)” can’t be replaced: the item being moved is inside it.")
  }

  /// Only Merge asks this; worded unlike the buttons, which are about the
  /// two folders as a whole.
  private var mergePolicyPicker: some View {
    Picker("When merging, files with the same name:", selection: $walkthrough.mergePolicy) {
      Text("Keep both files").tag(Resolution.keepBoth)
      Text("Replace the old one").tag(Resolution.replace)
      Text("Keep the old one").tag(Resolution.skip)
    }
    .fixedSize()
    .help(
      "Used when you choose Merge: the folders are combined and only clashing files inside follow this choice."
    )
  }

  private func buttons(_ conflict: Conflict) -> some View {
    let defaultChoice = ConflictWalkthrough.defaultChoice(for: conflict)
    return HStack {
      Button("Stop", role: .cancel) {
        pending.decide(.cancel)
        dismiss()
      }
      .keyboardShortcut(.cancelAction)
      .help("Cancel the whole operation; nothing has been copied or moved yet")
      Spacer()
      ForEach(ConflictWalkthrough.choices(for: conflict), id: \.self) { choice in
        let button = Button(Self.title(of: choice)) { decide(choice) }
          .help(Self.help(for: choice))
        if choice == defaultChoice {
          button.keyboardShortcut(.defaultAction)
        } else {
          button
        }
      }
    }
  }

  private func decide(_ choice: Resolution) {
    walkthrough.choose(choice)
    guard walkthrough.isFinished else { return }
    pending.decide(
      .proceed(resolutions: walkthrough.resolutions, mergePolicy: walkthrough.mergePolicy))
    dismiss()
  }

  private static func title(of choice: Resolution) -> LocalizedStringKey {
    switch choice {
    case .skip: return "Skip"
    case .replace: return "Replace"
    case .keepBoth: return "Keep Both"
    case .merge: return "Merge"
    }
  }

  private static func help(for choice: Resolution) -> LocalizedStringKey {
    switch choice {
    case .skip: return "Leave this item where it is and do not transfer it"
    case .replace: return "The item already there goes to the Trash; Undo brings it back"
    case .keepBoth: return "The arriving item gets a number: “name 2”"
    case .merge: return "Combine the two folders"
    }
  }
}

/// One side of the comparison: icon, size, date, and the badges this side earned.
private struct ConflictItemCard: View {
  let title: String
  let url: URL
  let isFolder: Bool
  let size: Int64?
  let date: Date?
  let side: ConflictWalkthrough.Side
  let comparison: ConflictWalkthrough.Comparison

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
      Image(nsImage: IconProvider.icon(for: url, isFolder: isFolder)).resizable().frame(
        width: 48, height: 48)
      HStack(spacing: 6) {
        Text(
          isFolder
            ? String(localized: "Folder") : Formatters.fileSize.string(fromByteCount: size ?? 0))
        if comparison.larger == side { badge("larger") }
      }
      HStack(spacing: 6) {
        Text(Formatters.date(date))
        if comparison.newer == side { badge("newer") }
      }
    }
    .font(.callout)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(12)
    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
    .overlay(
      RoundedRectangle(cornerRadius: 8)
        .stroke(side == .incoming ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.12)))
  }

  private func badge(_ text: LocalizedStringKey) -> some View {
    Text(text)
      .font(.caption2.weight(.medium))
      .padding(.horizontal, 6).padding(.vertical, 1)
      .background(Capsule().fill(Color.green.opacity(0.18)))
      .foregroundStyle(Color.green)
  }
}
