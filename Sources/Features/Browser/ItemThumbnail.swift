import SwiftUI

/// Quick Look thumbnail with the file icon as placeholder, loaded in
/// `.task(id:)` so scrolling away cancels the request. The id carries the
/// modification date and the pane's icon revision (⌘R) so an edited
/// or reloaded file is re-rendered. Shared by grid, filmstrip and Properties.
struct ItemThumbnail: View {
  let item: FileItem
  let side: CGFloat
  var iconRevision = 0
  /// Grid cells round and shadow real thumbnails; the filmstrip keeps them flat.
  var rounded = false

  @Environment(\.displayScale) private var displayScale
  @State private var thumbnail: CGImage?

  var body: some View {
    Group {
      if let thumbnail {
        Image(decorative: thumbnail, scale: displayScale)
          .resizable()
          .interpolation(.high)
          .scaledToFit()
          .clipShape(RoundedRectangle(cornerRadius: rounded ? 3 : 0))
          .shadow(radius: rounded ? 1 : 0, y: rounded ? 1 : 0)
      } else {
        Image(nsImage: IconProvider.icon(for: item))
          .resizable()
          .interpolation(.high)
          .scaledToFit()
      }
    }
    .frame(width: side, height: side)
    .task(
      id: "\(item.id)|\(item.modified?.timeIntervalSince1970 ?? 0)|\(Int(side))|\(iconRevision)"
    ) {
      thumbnail = nil
      // Folders, archive entries, broken links and links into network volumes use the icon.
      guard !item.sortsAsFolder, item.url.isFileURL, !item.isBrokenLink,
        item.link?.target != .remote
      else { return }
      let image = await ThumbnailService.shared.thumbnail(
        for: item.url, modified: item.modified, side: side, scale: displayScale)
      if !Task.isCancelled { thumbnail = image }
    }
  }
}

/// Plugin badge (or the search "matched in contents" badge) over an icon's corner.
struct PluginBadge: View {
  let badge: (symbol: String, color: String)?
  let size: CGFloat

  var body: some View {
    if let badge {
      Image(systemName: badge.symbol)
        .font(.system(size: size, weight: .bold))
        .foregroundStyle(TagColors.color(for: badge.color))
        .background(Circle().fill(Color(nsColor: .windowBackgroundColor)).padding(-1))
        .offset(x: 3, y: 3)
    }
  }
}
