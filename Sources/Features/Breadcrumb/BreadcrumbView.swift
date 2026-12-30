import SwiftUI

/// Clickable path segments; Cmd+L or a click on the empty area switches to a
/// text field that accepts a typed path (tilde expanded, validated before navigating).
struct BreadcrumbView: View {
  @Bindable var pane: PaneModel
  @FocusState private var fieldFocused: Bool
  @State private var text = ""
  @State private var copied = false

  private static let maxVisibleSegments = 6

  var body: some View {
    HStack(spacing: 2) {
      if pane.isEditingPath {
        TextField("Folder path", text: $text)
          .textFieldStyle(.roundedBorder)
          .focused($fieldFocused)
          .onSubmit { commit() }
          .onExitCommand { pane.isEditingPath = false }
          // The NSTableView does not take key focus away from the field, so
          // @FocusState never flips: a click anywhere outside the field cancels.
          .overlay { ClickOutsideCanceller { pane.isEditingPath = false }.allowsHitTesting(false) }
      } else {
        segmentsView
        Spacer(minLength: 12)
          .frame(maxWidth: .infinity)
          .contentShape(Rectangle())
          .onTapGesture { pane.isEditingPath = true }
        // Explicit controls: edit the path as text, copy it.
        Button {
          pane.isEditingPath = true
        } label: {
          // The pencil glyph has a small footprint: size it up explicitly so it
          // reads as big as the two-document icon next to it.
          Image(systemName: "pencil").font(.system(size: 16, weight: .semibold))
        }
        .buttonStyle(HoverIconButtonStyle())
        .foregroundStyle(.secondary)
        .help("Edit Path (⌘L)")
        .padding(.trailing, 6)
        Button {
          guard let address = LocationText.address(of: pane.currentURL) else { return }
          PasteboardService.shared.copyString(address)
          copied = true
          Task {
            try? await Task.sleep(for: Timing.copiedFeedback)
            copied = false
          }
        } label: {
          Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 13))
        }
        .buttonStyle(HoverIconButtonStyle())
        .foregroundStyle(copied ? .green : .secondary)
        .help("Copy Path")
        .disabled(LocationText.address(of: pane.currentURL) == nil)
      }
    }
    .padding(.horizontal, 8)
    .frame(height: PaneChrome.barHeight)
    .background(.bar)
    .onChange(of: pane.isEditingPath) { _, editing in
      if editing {
        text = pane.isRemote ? pane.currentURL.absoluteString : pane.currentURL.path
        fieldFocused = true
      }
    }
    .onChange(of: fieldFocused) { _, focused in
      if !focused && pane.isEditingPath { pane.isEditingPath = false }
    }
  }

  private struct Segment: Identifiable {
    let url: URL
    let title: String
    var id: String { url.path }
  }

  /// Real folders down to the archive file, the archive itself, then its inner
  /// folders; on a server, the server then its folders.
  private var segments: [Segment] {
    if RemoteURL.isRemote(pane.currentURL) {
      return RemoteURL.segments(of: pane.currentURL).map { Segment(url: $0.url, title: $0.title) }
    }
    if let place = PlaceURL.place(of: pane.currentURL) {
      if case .tag(let name) = place {
        return [Segment(url: pane.currentURL, title: String(localized: "Tag: \(name)"))]
      }
      return [Segment(url: pane.currentURL, title: place.title)]
    }
    // "iCloud Drive › Numbers": iCloud folders are named as iCloud Drive shows them, not by container paths
    if let cloud = CloudDrive.segments(of: pane.currentURL) {
      return cloud.map { Segment(url: $0.url, title: $0.title) }
    }
    let location = ArchiveURL.location(of: pane.currentURL)
    let onDisk = location?.archiveFile ?? pane.currentURL.standardizedFileURL
    var url = StandardLocations.root
    var result: [Segment] = [Segment(url: url, title: StandardLocations.displayName(for: url))]
    for component in onDisk.pathComponents.dropFirst() {
      url = url.appendingPathComponent(component, isDirectory: true)
      result.append(Segment(url: url, title: component))
    }
    guard let location else { return result }
    result[result.count - 1] = Segment(
      url: ArchiveURL.root(of: location.archiveFile), title: location.archiveFile.lastPathComponent)
    var inner = ""
    for component in location.innerPath.split(separator: "/") {
      inner = inner.isEmpty ? String(component) : inner + "/" + component
      result.append(
        Segment(url: ArchiveURL.child(of: location, innerPath: inner), title: String(component)))
    }
    return result
  }

  @ViewBuilder
  private var segmentsView: some View {
    let all = segments
    if all.count > Self.maxVisibleSegments {
      segmentButton(all[0])
      separator
      Menu {
        ForEach(all.dropFirst().dropLast(Self.maxVisibleSegments - 2)) { segment in
          Button(NameDirection.plain(segment.title)) { pane.navigate(to: segment.url) }
        }
      } label: {
        Text("…")
      }
      .menuStyle(.borderlessButton)
      .fixedSize()
      .modifier(BreadcrumbSegmentHighlight())
      ForEach(all.suffix(Self.maxVisibleSegments - 2)) { segment in
        separator
        segmentButton(segment)
      }
    } else {
      ForEach(Array(all.enumerated()), id: \.element.id) { index, segment in
        if index > 0 { separator }
        segmentButton(segment)
      }
    }
  }

  private var separator: some View {
    // "forward" follows the reading direction: the path reads from the right in a right-to-left layout.
    Image(systemName: "chevron.forward")
      .font(.caption2)
      .foregroundStyle(.tertiary)
  }

  private func segmentButton(_ segment: Segment) -> some View {
    BreadcrumbSegmentButton(pane: pane, segment: segment)
  }

  private struct BreadcrumbSegmentButton: View {
    let pane: PaneModel
    let segment: Segment
    @State private var targeted = false

    var body: some View {
      Button(NameDirection.plain(segment.title)) { pane.navigate(to: segment.url) }
        .buttonStyle(BreadcrumbSegmentStyle(dropTargeted: targeted))
        .foregroundStyle(segment.url == pane.currentURL ? .primary : .secondary)
        .lineLimit(1)
        .transferDrop(
          into: segment.url.isFileURL ? segment.url : nil, pane: pane, targeted: $targeted)
    }
  }

  /// Every probe of the typed path touches the disk, so all of them run off
  /// the main actor: a path on a dead share must not freeze the window.
  private func commit() {
    let typed = text
    // A server address typed in full goes straight to the server's provider.
    if let remote = URL(string: typed.trimmingCharacters(in: .whitespaces)),
      RemoteURL.isRemote(remote), remote.host != nil,
      pane.providers.provider(forScheme: remote.scheme ?? "") != nil
    {
      pane.isEditingPath = false
      pane.navigate(to: remote)
      return
    }
    Task {
      // A typed archive path enters the archive.
      let file = await Task.detached(priority: .userInitiated) {
        FSAccess.fileURL(fromTyped: typed)
      }.value
      if let archive = file,
        ArchiveFormat.isSupportedArchive(
          name: archive.lastPathComponent, contentTypeIdentifier: nil)
      {
        pane.isEditingPath = false
        pane.navigate(to: ArchiveURL.root(of: archive))
        return
      }
      guard let url = FSAccess.directoryURL(fromTyped: typed) else {
        FeedbackService.beep()
        return
      }
      // A folder that is there but may not be read is entered too: the pane says why.
      let ok = await pane.isDirectory(url)
      if ok {
        pane.navigate(to: url)
        pane.isEditingPath = false
      } else {
        FeedbackService.beep()
        fieldFocused = true
      }
    }
  }
}
