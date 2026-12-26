import Foundation

/// Quick Look (Space): what the panel shows. The view hands `quickLookItems`
/// to `QuickLookPanel`; the panel browses several items itself and moves
/// the selection when it shows one.
extension PaneModel {
  /// Space and File ▸ Quick Look: opens Quick Look on the selection, or closes it.
  func toggleQuickLook() {
    if quickLookItems != nil {
      closeQuickLook()
    } else {
      showQuickLook()
    }
  }

  func closeQuickLook() {
    quickLookGeneration += 1
    quickLookItems = nil
  }

  /// Points Quick Look at the selection, in listing order. An item in an
  /// archive or on a server is extracted or downloaded first and shown alone:
  /// fetching every selected one would make a look wait for all of them.
  func showQuickLook() { showQuickLook(selectedItems) }

  /// Quick Look on a row of the sidebar tree; the selection stays.
  func showQuickLook(of item: FileItem) { showQuickLook([item]) }

  private func showQuickLook(_ selected: [FileItem]) {
    guard let first = selected.first else { return }
    quickLookGeneration += 1
    if selected.allSatisfy({ $0.url.isFileURL }) {
      quickLookItems = selected.map(\.url)
      return
    }
    // Not through `perform`: arrowing through an archive while an entry is
    // still extracting must replace that extraction, not beep "waiting".
    let generation = quickLookGeneration
    quickLookTask?.cancel()
    quickLookTask = Task { [weak self] in
      guard let self else { return }
      do {
        guard
          let local = try await self.localURLs(
            for: [first.url], retry: { self.showQuickLook(selected) }),
          let url = local.first, generation == self.quickLookGeneration
        else { return }
        // A look at a server's file is no place to save into: nothing would
        // carry the change back.
        if RemoteURL.isRemote(first.url) { RemoteCache.makeReadOnly(url) }
        self.quickLookItems = [url]
      } catch is CancellationError {
      } catch {
        guard generation == self.quickLookGeneration else { return }
        self.alertMessage = String(
          localized: "Quick Look failed: \(ErrorText.message(for: error))")
      }
    }
  }

  /// While Quick Look is open it follows the selection;
  /// an emptied selection leaves the last look on screen.
  func quickLookFollowSelection() {
    guard quickLookItems != nil, !selection.isEmpty else { return }
    showQuickLook()
  }
}
