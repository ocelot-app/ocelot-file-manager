import Foundation

/// Watches ONE directory for changes via a DispatchSource on an O_EVTONLY
/// descriptor. The descriptor is closed in the cancel handler, so every
/// watcher costs exactly one fd while alive and none afterwards.
/// Events arrive on a background queue — hop to the main actor before touching models.
public final class DirectoryWatcher {
  /// Events come in bursts (a copy, a save through a temporary file): wait
  /// this long after the last one before re-listing.
  public static let debounce: Duration = .milliseconds(200)

  public struct Event: OptionSet, Sendable, Hashable {
    public let rawValue: UInt
    public init(rawValue: UInt) { self.rawValue = rawValue }
    public static let write = Event(rawValue: 1 << 0)  // entries added/removed/renamed inside
    public static let rename = Event(rawValue: 1 << 1)  // the watched directory itself was renamed
    public static let delete = Event(rawValue: 1 << 2)  // the watched directory itself was deleted
    public static let link = Event(rawValue: 1 << 3)
    public static let revoke = Event(rawValue: 1 << 4)  // volume unmounted / access revoked

    /// True when the watched directory itself is gone, moved, or unreachable.
    public var affectsDirectoryItself: Bool {
      contains(.rename) || contains(.delete) || contains(.revoke)
    }

    init(_ flags: DispatchSource.FileSystemEvent) {
      var event = Event()
      if flags.contains(.write) { event.insert(.write) }
      if flags.contains(.rename) { event.insert(.rename) }
      if flags.contains(.delete) { event.insert(.delete) }
      if flags.contains(.link) { event.insert(.link) }
      if flags.contains(.revoke) { event.insert(.revoke) }
      self = event
    }
  }

  public let url: URL
  private let source: DispatchSourceFileSystemObject
  private var cancelled = false

  /// Returns nil when the directory cannot be opened (missing, no permission).
  public convenience init?(url: URL, handler: @escaping @Sendable (Event) -> Void) {
    let fd = open(url.standardizedFileURL.path, O_EVTONLY)
    guard fd >= 0 else { return nil }
    self.init(descriptor: fd, url: url, handler: handler)
  }

  /// Watches an already opened O_EVTONLY descriptor (opened off the main
  /// actor with a deadline, as on a share); the watcher owns and closes it.
  public init(descriptor fd: Int32, url: URL, handler: @escaping @Sendable (Event) -> Void) {
    self.url = url.standardizedFileURL
    // Somebody waits for the new file to appear: at utility priority a busy
    // Mac holds the event back. The handler only passes it on.
    let source = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: fd, eventMask: [.write, .rename, .delete, .link, .revoke],
      queue: DispatchQueue.global(qos: .userInitiated))
    // Weak capture: a strong one would form a cycle through the source's own handler.
    source.setEventHandler { [weak source] in
      guard let source else { return }
      handler(Event(source.data))
    }
    source.setCancelHandler { close(fd) }
    self.source = source
    source.resume()
  }

  public func cancel() {
    guard !cancelled else { return }
    cancelled = true
    source.cancel()
  }

  deinit { cancel() }
}
