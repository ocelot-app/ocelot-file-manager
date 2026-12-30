import SwiftUI

/// Appears while a query is active: scope, kind, date, size, match mode, grouping, live count.
struct SearchFilterBar: View {
  @Bindable var pane: PaneModel

  /// A pop-up button shows its widest item, so these caps decide which titles
  /// get cut: they leave room for the longest translation (`make strings-check`
  /// measures every language against them).
  private static let filterPopUpWidth: CGFloat = 170
  private static let groupingPopUpWidth: CGFloat = 160
  private static let tagsMenuWidth: CGFloat = 125

  var body: some View {
    HStack(spacing: 10) {
      fieldPicker

      // A server, a tag or Recents is searched as it is listed: no subfolders.
      if !pane.listsVirtually {
        Picker("Scope", selection: $pane.searchFilters.deep) {
          Text("This Folder").tag(false)
          Text("Include Subfolders").tag(true)
        }
        .labelsHidden()
        .frame(width: 160)
      }

      picker("Kind", $pane.searchFilters.kind, SearchKind.allCases) { $0.title }
      picker("Date", $pane.searchFilters.date, SearchDate.allCases) { $0.title }
      picker("Size", $pane.searchFilters.size, SearchSize.allCases) { $0.title }
      // One general name search (wildcards * and ? just work) plus Regex; no
      // separate Glob mode — `.glob` survives only for saved searches.
      // Spotlight has no regex: the picker only applies to names
      if pane.searchFilters.field != .contents {
        picker(
          "Match", $pane.searchFilters.matchMode, SearchMatchMode.allCases.filter { $0 != .glob }
        ) { $0.title }
      }

      tagsMenu

      if !pane.isInsideArchive && !pane.listsVirtually {
        Toggle("In Archives", isOn: $pane.searchFilters.includeArchives)
          .toggleStyle(.checkbox)
          .help(
            "Also look inside zip, tar and other archives met along the way (up to 200 MB each)")
      }

      Picker("Group", selection: $pane.resultGrouping) {
        ForEach(ResultGrouping.allCases, id: \.self) { Text($0.title).tag($0) }
      }
      .labelsHidden()
      .frame(maxWidth: Self.groupingPopUpWidth)
      .help("Group results by folder or by where the text matched")

      Spacer()

      if pane.isSearchRunning { ProgressView().controlSize(.small) }
      Text(countText)
        .font(.callout)
        .foregroundStyle(.secondary)
        .monospacedDigit()
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
    .background(.bar)
  }

  // Name = our walk; Contents = Spotlight's text index; Everything = both, merged.
  // Inside an archive only names exist (Spotlight does not index archive contents).
  @ViewBuilder private var fieldPicker: some View {
    if !pane.isInsideArchive && !pane.listsVirtually {
      Picker("Search In", selection: $pane.searchFilters.field) {
        ForEach(SearchField.allCases, id: \.self) { Text($0.title).tag($0) }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .frame(width: 230)
      .help(
        "Name: file and folder names. Contents: text inside documents via Spotlight (indexed volumes only). Everything: both, merged. Prefixes narrow by both at once: name:*.pdf content:invoice"
      )
    }
  }

  private var tagsMenu: some View {
    Menu(pane.searchFilters.tags.isEmpty ? "Tags" : "Tags (\(pane.searchFilters.tags.count))") {
      ForEach(TagService.standardTags, id: \.self) { tag in
        Toggle(
          isOn: Binding(
            get: { pane.searchFilters.tags.contains(tag) },
            set: { on in
              if on {
                pane.searchFilters.tags.insert(tag)
              } else {
                pane.searchFilters.tags.remove(tag)
              }
            })
        ) {
          Label {
            Text(tag)
          } icon: {
            TagColors.menuDot(for: tag)
          }
        }
      }
    }
    .frame(maxWidth: Self.tagsMenuWidth)
  }

  private var countText: String {
    let n = pane.searchResults.count
    if pane.searchCapped { return String(localized: "\(n)+ results — refine your search") }
    let results = n == 1 ? String(localized: "1 result") : String(localized: "\(n) results")
    let plan = pane.currentSearchQuery.plan
    if plan == .contents || plan == .both(intersect: true) {
      return pane.isSearchRunning
        ? String(localized: "Searching with Spotlight…")
        : String(localized: "\(results) · Spotlight")
    }
    guard pane.isSearchRunning else {
      return pane.searchSkippedContents ? String(localized: "\(results) · names only") : results
    }
    let scanned = pane.searchScanned.formatted()
    return n == 0
      ? String(localized: "Searching… \(scanned) items checked")
      : String(localized: "\(results) · \(scanned) items checked")
  }

  private func picker<T: Hashable>(
    _ title: LocalizedStringKey, _ binding: Binding<T>, _ all: [T],
    label: @escaping (T) -> String
  ) -> some View {
    Picker(title, selection: binding) {
      ForEach(all, id: \.self) { Text(label($0)).tag($0) }
    }
    .labelsHidden()
    .frame(maxWidth: Self.filterPopUpWidth)
  }
}
