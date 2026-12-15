import Foundation

/// Watches a folder's CONTENTS plus the LOCATION of the folder and every
/// ancestor. kqueue only reports rename/delete for the exact vnode, so a
/// renamed grandparent is invisible to a single watcher — this one covers the
/// chain (one fd per level, root excluded).
public final class DirectoryPathWatcher {
  public enum Change: Sendable, Equatable {
    /// Entries inside the folder changed.
    case contents
    /// The folder itself (false) or one of its ancestors (true) was renamed,
    /// deleted, or became unreachable. Re-resolve the folder's location.
    case location(ancestor: Bool)
  }

  public let url: URL
  private var watchers: [DirectoryWatcher] = []

  /// Nil when the folder itself cannot be watched; missing ancestor watchers are tolerated.
  public init?(url: URL, handler: @escaping @Sendable (Change) -> Void) {
    let standardized = url.standardizedFileURL
    guard
      let own = DirectoryWatcher(
        url: standardized,
        handler: { event in
          handler(event.affectsDirectoryItself ? .location(ancestor: false) : .contents)
        })
    else { return nil }
    self.url = standardized
    watchers.append(own)

    var cursor = standardized
    while let parent = StandardLocations.parent(of: cursor), parent.path != "/" {
      if let watcher = DirectoryWatcher(
        url: parent,
        handler: { event in
          if event.affectsDirectoryItself { handler(.location(ancestor: true)) }
        })
      {
        watchers.append(watcher)
      }
      cursor = parent
    }
  }

  /// Live descriptors held (folder + watched ancestors).
  public var descriptorCount: Int { watchers.count }

  public func cancel() {
    for watcher in watchers { watcher.cancel() }
    watchers.removeAll()
  }

  deinit { cancel() }
}
