import Foundation

/// Folder sizes in the listing: no button, no
/// switch. On local volumes the list measures the folders on screen and
/// Properties measure their folder to the end with a live total. All numbers
/// come from the app-wide FolderSizeService.
extension PaneModel {
  enum FolderSizeState: Equatable {
    /// Not a folder on disk, or on a network volume: nothing to show.
    case unavailable
    case unknown
    case computing
    /// `complete == false`: the walk stopped at its budget or met folders it
    /// could not read, so the number is a lower bound.
    case known(Int64, complete: Bool)
  }

  /// Re-sorting by size waits this long after the last result, so a burst of
  /// results re-sorts a big listing once.
  static let sizeResortDebounce: Duration = .milliseconds(300)

  /// Sizes are shown and measured in local folders — never inside an archive,
  /// never on a network volume (a dead server would hold the walk).
  var folderSizesEnabled: Bool {
    folderSizes != nil && currentURL.isFileURL && !isNetworkVolume
  }

  /// The Size header's tooltip while background sizes wait for Full Disk
  /// Access, so a column of "—" explains itself; nil otherwise.
  var folderSizesHint: String? {
    guard folderSizesEnabled, folderSizes?.waitsForDiskAccess == true else { return nil }
    return String(
      localized:
        "Folder sizes are off until Ocelot has Full Disk Access (Settings ▸ Access & Startup).")
  }

  /// Properties can show an item from elsewhere (a result, a sidebar row):
  /// its own place decides, not the folder of the pane.
  private func measures(_ item: FileItem) -> Bool {
    item.isNavigable && item.url.isFileURL && !MountTable.shared.isNetwork(item.url)
  }

  func folderSizeState(for item: FileItem) -> FolderSizeState {
    guard measures(item), let folderSizes else {
      return .unavailable
    }
    let computing = folderSizes.isComputing(item.id)
    if let entry = folderSizes.cachedEntry(for: item) {
      // Without background sizes nobody will re-measure a changed folder: no stale number.
      if entry.stale, !folderSizes.backgroundEnabled, !computing { return .unknown }
      return .known(entry.bytes, complete: entry.isExact)
    }
    return computing ? .computing : .unknown
  }

  /// Size column text: a file's size, a measured folder's size ("> 12 GB" when
  /// the walk stopped early), or "—".
  func sizeText(for item: FileItem) -> String {
    guard case .known(let bytes, let complete) = folderSizeState(for: item) else {
      return Formatters.size(of: item)
    }
    let text = Formatters.fileSize.string(fromByteCount: bytes)
    return complete ? text : String(localized: "> \(text)")
  }

  // MARK: Requests

  /// The list reports which rows are on screen; only those folders are measured.
  func visibleItemsChanged(_ visible: [FileItem]) {
    guard let folderSizes else { return }
    guard folderSizesEnabled, viewMode == .list else {
      folderSizes.cancel(owner: id)
      return
    }
    folderSizes.setVisible(visible, owner: id)
  }

  /// A listing landed: stored sizes of its subfolders come into memory.
  func folderSizesListingLoaded(_ listing: [FileItem]) {
    guard folderSizesEnabled else { return }
    folderSizes?.listingLoaded(listing, in: currentURL)
  }

  /// Properties show `item`: measure it to the end, with a live total.
  func measureForProperties(_ item: FileItem) {
    guard measures(item), let folderSizes else { return }
    folderSizes.measure(item, owner: propertiesSizeOwner)
  }

  func stopMeasuringForProperties() {
    folderSizes?.cancel(owner: propertiesSizeOwner)
  }

  /// Live total of the walk Properties started for `item`, while it runs.
  func liveFolderSize(for item: FileItem) -> Int64? {
    folderSizes?.liveTotals[item.id]
  }

  /// Measured sizes for a size sort of `source`; empty for any other sort.
  func folderSizesForSorting(_ source: [FileItem]) -> [FileItem.ID: Int64] {
    guard sortSpec.field == .size, folderSizesEnabled, let folderSizes else { return [:] }
    return folderSizes.knownSizes(for: source)
  }

  /// Wired by the app: sizes that started or landed anywhere. Only paths in
  /// this listing matter; a size sort follows the numbers after a short pause.
  func folderSizesDidChange(_ paths: Set<String>) {
    let inspected = window?.inspectedRow?.item.id
    guard paths.contains(where: { $0 == inspected || index(of: $0) != nil }) else { return }
    folderSizeTick &+= 1
    guard sortSpec.field == .size else { return }
    sizeResortTask?.cancel()
    sizeResortTask = Task { [weak self] in
      try? await Task.sleep(for: Self.sizeResortDebounce)
      guard !Task.isCancelled, let self else { return }
      self.resortForNewValues()
    }
  }

  /// Leaving a folder (navigation, retirement): its pending walks are no longer wanted.
  func dropFolderSizeRequests() {
    folderSizes?.cancel(owner: id)
    sizeResortTask?.cancel()
    sizeResortTask = nil
  }
}
