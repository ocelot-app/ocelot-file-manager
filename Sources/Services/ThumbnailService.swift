import CoreGraphics
import Foundation
import QuickLookThumbnailing

/// Quick Look thumbnails, generated off the main thread, LRU-cached, cancellable.
/// Views request in `.task(id:)` so scrolling away cancels the QL request.
actor ThumbnailService {
  static let shared = ThumbnailService()

  private let capacity: Int
  private var cache: [String: CGImage] = [:]
  private var order: [String] = []  // least-recently-used first

  init(capacity: Int = 500) { self.capacity = capacity }

  func thumbnail(for url: URL, modified: Date?, side: CGFloat, scale: CGFloat) async -> CGImage? {
    let key = "\(url.path)|\(modified?.timeIntervalSince1970 ?? 0)|\(Int(side))"
    if let hit = cache[key] {
      touch(key)
      return hit
    }

    let request = QLThumbnailGenerator.Request(
      fileAt: url,
      size: CGSize(width: side, height: side),
      scale: scale,
      representationTypes: .thumbnail)

    let image: CGImage? = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
          continuation.resume(returning: representation?.cgImage)
        }
      }
    } onCancel: {
      QLThumbnailGenerator.shared.cancel(request)
    }

    if let image, !Task.isCancelled { store(key, image) }
    return image
  }

  func invalidate(_ url: URL) {
    let prefix = url.path + "|"
    for key in cache.keys where key.hasPrefix(prefix) {
      cache[key] = nil
      order.removeAll { $0 == key }
    }
  }

  /// Hard reload of a folder: every listed item's thumbnails are dropped at once.
  func invalidate(_ urls: [URL]) {
    let prefixes = Set(urls.map { $0.path + "|" })
    let stale = cache.keys.filter { key in
      guard let bar = key.firstIndex(of: "|") else { return false }
      return prefixes.contains(String(key[...bar]))
    }
    guard !stale.isEmpty else { return }
    let staleSet = Set(stale)
    for key in stale { cache[key] = nil }
    order.removeAll { staleSet.contains($0) }
  }

  private func touch(_ key: String) {
    order.removeAll { $0 == key }
    order.append(key)
  }

  private func store(_ key: String, _ image: CGImage) {
    cache[key] = image
    touch(key)
    while order.count > capacity, let oldest = order.first {
      order.removeFirst()
      cache[oldest] = nil
    }
  }
}
