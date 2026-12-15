import SwiftUI

/// Properties ▸ Tags: the item's tags as small chips (colour dot, name, ×)
/// and a "+" that opens a picker — the seven colour tags as dots, a name
/// field and suggestions. Tags are the system's, shared with every app:
/// changes apply at once.
struct TagChipsSection: View {
  let pane: PaneModel
  let item: FileItem
  @State private var picking = false

  var body: some View {
    Text("Tags").font(.subheadline.bold())
    FlowLayout(spacing: 6) {
      ForEach(item.tagNames, id: \.self) { tag in
        TagChip(tag: tag) { pane.toggleTag(tag, on: [item]) }
      }
      Button {
        picking = true
      } label: {
        Image(systemName: "plus")
          .font(.caption.bold())
          .frame(width: 22, height: 22)
          .background(Color.primary.opacity(0.08), in: Circle())
          .contentShape(Circle())
      }
      .buttonStyle(.plain)
      .help("Add a tag")
      .popover(isPresented: $picking, arrowEdge: .bottom) {
        TagPicker(pane: pane, item: item)
      }
    }
  }
}

private struct TagChip: View {
  let tag: String
  let remove: () -> Void

  var body: some View {
    HStack(spacing: 4) {
      if TagService.standardTags.contains(tag) {
        Circle().fill(TagColors.color(for: tag)).frame(width: 8, height: 8)
      }
      Text(tag).font(.caption).lineLimit(1)
      RemoveTagButton(action: remove).help("Remove the tag")
    }
    .padding(.leading, 7).padding(.trailing, 2).padding(.vertical, 1)
    .background(Color.primary.opacity(0.08), in: Capsule())
  }
}

/// A small × whose click area is a whole square around the glyph: a plain
/// button only reacts on the glyph's own pixels, and an 8 pt × is easy to miss.
private struct RemoveTagButton: View {
  let action: () -> Void
  /// Comfortable to hit, still small enough for a chip.
  private static let hitSize: CGFloat = 18

  var body: some View {
    Button(action: action) {
      Image(systemName: "xmark")
        .font(.system(size: 8, weight: .bold))
        .foregroundStyle(.secondary)
        .frame(width: Self.hitSize, height: Self.hitSize)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}

/// The "+" popover: colour dots toggle the colour tags; a typed name (Return)
/// or a suggestion adds a text tag and remembers it for next time. A
/// remembered tag can be forgotten with its ×; tags seen in the folder stay
/// suggested while files there carry them.
private struct TagPicker: View {
  let pane: PaneModel
  let item: FileItem
  @State private var text = ""
  @State private var recent = AppSettings.recentTags
  /// Suggestions shown at most; the field narrows the rest.
  private static let maxSuggestions = 8

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        ForEach(TagService.standardTags, id: \.self) { tag in
          let isSet = item.tagNames.contains(tag)
          Button {
            pane.toggleTag(tag, on: [item])
          } label: {
            Circle().fill(TagColors.color(for: tag)).frame(width: 18, height: 18)
              .overlay {
                if isSet {
                  Image(systemName: "checkmark").font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                }
              }
          }
          .buttonStyle(.plain)
          .help(tag)
        }
      }
      TextField("Tag name", text: $text)
        .textFieldStyle(.roundedBorder)
        .onSubmit { add(text) }
        .onChange(of: text) { _, typed in pane.isEditingInspector = !typed.isEmpty }
      let suggestions = TagEditing.suggestions(
        query: text, recent: recent,
        listed: Array(Set(pane.items.flatMap(\.tagNames))), set: item.tagNames)
      if !suggestions.isEmpty {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(suggestions.prefix(Self.maxSuggestions), id: \.self) { tag in
            suggestionRow(tag)
          }
        }
      }
    }
    .padding(12)
    .frame(width: 230)
    .onDisappear { pane.isEditingInspector = false }
  }

  /// The whole row adds the tag, not only its letters.
  private func suggestionRow(_ tag: String) -> some View {
    HStack(spacing: 2) {
      Button {
        add(tag)
      } label: {
        Text(tag).lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.vertical, 3)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      if TagEditing.contains(tag, in: recent) {
        RemoveTagButton { forget(tag) }.help("Remove from recent tags")
      }
    }
  }

  private func add(_ typed: String) {
    guard let name = TagEditing.validName(typed) else { return }
    if !item.tagNames.contains(name) { pane.toggleTag(name, on: [item]) }
    recent = TagEditing.remembering(name, in: recent)
    AppSettings.recentTags = recent
    text = ""
  }

  private func forget(_ tag: String) {
    recent = TagEditing.forgetting(tag, in: recent)
    AppSettings.recentTags = recent
  }
}
