import CoreServices
import Foundation

/// One FSEvents stream: directory-level changes
/// anywhere under the watched paths, coalesced by the system, delivered on a
/// private queue and handed to the main actor in batches. Can start from a
/// stored event id to replay what changed while the app was not running.
final class FileSystemEvents: @unchecked Sendable {
  // @unchecked: `stream` is created, started and stopped on the main actor
  // only; the C callback reads nothing but the immutable `deliver` closure.
  struct Event: Sendable, Equatable {
    let path: String
    let id: UInt64
    /// FSEvents could not say what changed below `path` (dropped events, a burst): rescan it all.
    let subtreeChanged: Bool
    /// End of the replayed history: what follows is live.
    let historyDone: Bool
    /// The event id counter wrapped around: every stored id is meaningless.
    let idsWrapped: Bool
  }

  /// Changes are coalesced for this long by the system: a build writing
  /// thousands of files reaches us as a few batches, not thousands of calls.
  static let latency: CFTimeInterval = 2.0
  /// Tests watch their own sandbox and need no coalescing.
  static let testLatency: CFTimeInterval = 0.1

  private let latency: CFTimeInterval
  private var stream: FSEventStreamRef?
  private let queue = DispatchQueue(label: "dev.ocelot.fsevents", qos: .utility)
  fileprivate let deliver: @Sendable ([Event]) -> Void

  /// `deliver` runs on a private queue; callers hop to the main actor themselves.
  init(
    latency: CFTimeInterval = FileSystemEvents.latency,
    deliver: @escaping @Sendable ([Event]) -> Void
  ) {
    self.latency = latency
    self.deliver = deliver
  }

  /// Owners call `stop()` on the main actor before letting go. A stream still
  /// running here may be in a callback on `queue`, so this never waits on it:
  /// the stream is only stopped and released.
  deinit {
    assert(stream == nil, "FileSystemEvents released while running: call stop() first")
    if let stream {
      FSEventStreamStop(stream)
      FSEventStreamInvalidate(stream)
      FSEventStreamRelease(stream)
    }
  }

  /// The event the system has reached right now.
  static var currentEventID: UInt64 { FSEventsGetCurrentEventId() }

  /// The identity of the event database of the volume holding `path`; it
  /// changes when the database is reset or another disk boots.
  static func eventDatabaseID(for path: String) -> String? {
    var info = stat()
    guard stat(path, &info) == 0, let uuid = FSEventsCopyUUIDForDevice(info.st_dev) else {
      return nil
    }
    return CFUUIDCreateString(nil, uuid) as String
  }

  /// Starts watching `paths` (replaying from `since` when given), ignoring
  /// changes under `excluding` — at most 8 paths, the system's limit — so the
  /// app's own cache writes never wake it up.
  @MainActor
  func start(paths: [String], since: UInt64?, excluding: [String]) {
    stop()
    var context = FSEventStreamContext(
      version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
      retain: nil, release: nil, copyDescription: nil)
    let flags = FSEventStreamCreateFlags(
      kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot)
    let start =
      since.map { FSEventStreamEventId($0) } ?? FSEventStreamEventId(kFSEventStreamEventIdSinceNow)
    guard
      let created = FSEventStreamCreate(
        nil, fileSystemEventsCallback, &context, paths as CFArray, start,
        latency, flags)
    else { return }
    if !excluding.isEmpty {
      FSEventStreamSetExclusionPaths(created, Array(excluding.prefix(8)) as CFArray)
    }
    FSEventStreamSetDispatchQueue(created, queue)
    guard FSEventStreamStart(created) else {
      FSEventStreamInvalidate(created)
      FSEventStreamRelease(created)
      return
    }
    stream = created
  }

  func stop() {
    guard let stream else { return }
    FSEventStreamStop(stream)
    FSEventStreamInvalidate(stream)
    queue.sync {}  // a callback already running finishes before `self` may go away
    FSEventStreamRelease(stream)
    self.stream = nil
  }
}

/// C callback: converts one batch into plain values and hands it on.
private func fileSystemEventsCallback(
  _ stream: ConstFSEventStreamRef, _ info: UnsafeMutableRawPointer?, _ count: Int,
  _ paths: UnsafeMutableRawPointer, _ flags: UnsafePointer<FSEventStreamEventFlags>,
  _ ids: UnsafePointer<FSEventStreamEventId>
) {
  guard let info else { return }
  let owner = Unmanaged<FileSystemEvents>.fromOpaque(info).takeUnretainedValue()
  guard let list = unsafeBitCast(paths, to: NSArray.self) as? [String] else { return }
  var events: [FileSystemEvents.Event] = []
  events.reserveCapacity(count)
  for index in 0..<min(count, list.count) {
    let flag = Int(flags[index])
    let subtree =
      flag
      & (kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
        | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagRootChanged) != 0
    events.append(
      FileSystemEvents.Event(
        path: list[index], id: ids[index], subtreeChanged: subtree,
        historyDone: flag & kFSEventStreamEventFlagHistoryDone != 0,
        idsWrapped: flag & kFSEventStreamEventFlagEventIdsWrapped != 0))
  }
  owner.deliver(events)
}
