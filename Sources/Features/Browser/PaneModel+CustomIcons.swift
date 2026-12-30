import Foundation

/// Properties ▸ Change Icon… / Remove Custom Icon for folders only: a
/// file's icon tells what kind of file it is. The icon on disk is
/// snapshotted first, so one Undo step puts the previous custom icon back
/// (not merely the generic one).
extension PaneModel {
  /// Real folders on disk, not links (a link's icon is its target's) and
  /// not packages (an app's icon is its own). Whether the pane is free for
  /// the change right now is `perform`'s question, not this one.
  func canChangeIcon(of item: FileItem) -> Bool {
    item.isNavigable && item.url.isFileURL && item.link == nil && !isInsideArchive
  }

  /// Asks for a picture; it goes to `item`, whatever is chosen meanwhile.
  func chooseIcon(for item: FileItem) {
    Task {
      guard
        let image = await PanelService.chooseImage(
          title: String(localized: "Choose a Picture for the Icon"))
      else { return }
      changeIcon(of: item, toImageAt: image)
    }
  }

  func changeIcon(of item: FileItem, toImageAt imageURL: URL) {
    Task {
      let isTooBig = await Task.detached(priority: .userInitiated) {
        let size = (try? imageURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        return size > CustomIconService.maxImageBytes
      }.value
      guard !isTooBig else {
        let limit = Formatters.fileSize.string(
          fromByteCount: Int64(CustomIconService.maxImageBytes))
        alertMessage = String(localized: "The picture is larger than \(limit).")
        return
      }
      let data = await Task.detached(priority: .userInitiated) {
        try? Data(contentsOf: imageURL)
      }.value
      applyIcon(data, to: item, title: "Change Icon", emptyMeansFailure: true)
    }
  }

  func changeIcon(of item: FileItem, toImageData data: Data) {
    applyIcon(data, to: item, title: "Change Icon", emptyMeansFailure: true)
  }

  func removeCustomIcon(of item: FileItem) {
    applyIcon(nil, to: item, title: "Remove Custom Icon", emptyMeansFailure: false)
  }

  private func applyIcon(
    _ data: Data?, to item: FileItem, title resource: LocalizedStringResource,
    emptyMeansFailure: Bool
  ) {
    let title = String(localized: resource)
    guard canChangeIcon(of: item) else { return }
    if emptyMeansFailure && data == nil {
      alertMessage = String(localized: "\(title) failed: the picture could not be read.")
      return
    }
    let url = item.url
    Task {
      guard let (_, unlock) = await unlockingIfNeeded([url], title: title) else { return }
      // A refusal by `perform` or a failure leaves the item unlocked: Undo re-locks it.
      var unlockRegistered = false
      defer { if !unlockRegistered, let unlock { self.undo.register(unlock) } }
      await performMutation(title: title) {
        let before = try await Task.detached(priority: .userInitiated) { () -> CustomIconState in
          let state = try CustomIcons.snapshot(url)
          try CustomIconService.apply(data, to: url)
          return state
        }.value
        self.undo.register(
          Self.compose(unlock, .customIcon(title: title, url: url, state: before), title: title))
        unlockRegistered = true
        IconProvider.forget(url)
        self.iconsChanged()
      }
    }
  }

  /// Whether `item` carries a custom icon now (for "Remove Custom Icon"). Blocking-free.
  static func hasCustomIcon(_ item: FileItem) async -> Bool {
    guard item.url.isFileURL else { return false }
    let url = item.url
    return await Task.detached(priority: .utility) { CustomIcons.hasCustomIcon(url) }.value
  }
}
