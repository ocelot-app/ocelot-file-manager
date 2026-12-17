import Foundation

/// Bounds what a plugin can push at the host without a user action. Every
/// `notify`, `log` and stderr line becomes work on the main actor (a toast,
/// a log entry, a view update), and a script in a tight loop cannot be
/// stopped (PLUGINS.md §7): long text is cut, and past the rate the rest is
/// dropped — one line says how many. One limiter per plugin, any thread.
final class PluginOutputLimiter: @unchecked Sendable {
  /// A toast is a sentence and a log entry a line; longer text is cut here.
  static let maxNotificationLength = 4_096
  static let maxLogLineLength = 4_096
  /// Toasts wait in the window until dismissed: more than this many a minute is noise, not news.
  static let notificationsPerMinute = 10
  /// Room for a chatty tool's stderr, none for a loop.
  static let logLinesPerSecond = 100
  /// Each invalidation re-asks the plugin for the rows on screen; a few a
  /// second follow real events, more is a loop.
  static let invalidationsPerSecond = 10

  enum LogAdmission: Equatable {
    case allowed
    case dropped
    /// Allowed, after this many lines were dropped since the last allowed one.
    case allowedAfterDropping(Int)
  }

  /// Classic token bucket: `capacity` tokens, refilled at `perSecond`.
  private struct TokenBucket {
    let capacity: Double
    let perSecond: Double
    var tokens: Double
    var updated: TimeInterval

    init(capacity: Int, perSecond: Double, now: TimeInterval) {
      self.capacity = Double(capacity)
      self.perSecond = perSecond
      self.tokens = Double(capacity)
      self.updated = now
    }

    mutating func take(now: TimeInterval) -> Bool {
      tokens = min(capacity, tokens + max(0, now - updated) * perSecond)
      updated = now
      guard tokens >= 1 else { return false }
      tokens -= 1
      return true
    }
  }

  private let lock = NSLock()
  // Guarded by `lock`.
  private var notifications: TokenBucket
  private var logLines: TokenBucket
  private var invalidations: TokenBucket
  private var droppedLogLines = 0
  private let clock: () -> TimeInterval

  init(clock: @escaping () -> TimeInterval = { Date().timeIntervalSinceReferenceDate }) {
    self.clock = clock
    let now = clock()
    notifications = TokenBucket(
      capacity: Self.notificationsPerMinute, perSecond: Double(Self.notificationsPerMinute) / 60,
      now: now)
    logLines = TokenBucket(
      capacity: Self.logLinesPerSecond, perSecond: Double(Self.logLinesPerSecond), now: now)
    invalidations = TokenBucket(
      capacity: Self.invalidationsPerSecond, perSecond: Double(Self.invalidationsPerSecond),
      now: now)
  }

  func admitInvalidation() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return invalidations.take(now: clock())
  }

  func admitNotification() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return notifications.take(now: clock())
  }

  func admitLog() -> LogAdmission {
    lock.lock()
    defer { lock.unlock() }
    guard logLines.take(now: clock()) else {
      droppedLogLines += 1
      return .dropped
    }
    guard droppedLogLines > 0 else { return .allowed }
    let dropped = droppedLogLines
    droppedLogLines = 0
    return .allowedAfterDropping(dropped)
  }

  static func cut(_ text: String, to limit: Int) -> String {
    text.count <= limit ? text : String(text.prefix(limit)) + "…"
  }
}

extension PluginOutputLimiter {
  /// The levels the log shows; "stderr" is the host's own for a worker's stderr.
  static let levels: Set<String> = ["debug", "info", "warning", "error", "stderr"]

  /// A plugin's level is free text: anything else is shown as info.
  static func level(_ raw: String) -> String {
    let lowered = raw.lowercased()
    return levels.contains(lowered) ? lowered : "info"
  }
}

extension HostServices {
  /// The same services with one plugin's notifications and log lines bounded.
  func limited(by limiter: PluginOutputLimiter) -> HostServices {
    let notify = self.notify
    let log = self.log
    return HostServices(
      notify: { notice in
        guard limiter.admitNotification() else { return }
        let maxLength = PluginOutputLimiter.maxNotificationLength
        notify(
          PluginNotice(
            plugin: notice.plugin, title: PluginOutputLimiter.cut(notice.title, to: maxLength),
            body: PluginOutputLimiter.cut(notice.body, to: maxLength), level: notice.level))
      },
      openURL: openURL,
      log: { id, level, message in
        switch limiter.admitLog() {
        case .dropped:
          return
        case .allowedAfterDropping(let count):
          log(
            id, "warning",
            "\(count) log lines dropped (more than \(PluginOutputLimiter.logLinesPerSecond) per second)"
          )
        case .allowed:
          break
        }
        log(
          id, PluginOutputLimiter.level(level),
          PluginOutputLimiter.cut(message, to: PluginOutputLimiter.maxLogLineLength))
      },
      openInApp: openInApp,
      invalidateColumn: invalidateColumn,
      confirmFiles: confirmFiles)
  }
}
