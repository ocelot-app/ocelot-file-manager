import Foundation

/// One thing a window tells the user above its tabs.
struct WindowNotice: Equatable {
  enum Content: Equatable {
    case text(String)
    /// Items a download brought down under new names. A later download's
    /// items join this notice while it waits or shows: five copies are one
    /// sentence with one count, not five banners.
    case renamedDownloads([RenamedItem])
    /// A plugin's `notify`: drawn under a label of the app's own that names
    /// the plugin, so its text never reads as the app speaking.
    case plugin(PluginNotice)
    /// A command on a sidebar row made an item in a folder no pane shows.
    case made(CreatedRecord)
  }

  let level: NoticeLevel
  var content: Content

  var text: String {
    switch content {
    case .text(let text): return text
    case .renamedDownloads(let items): return Self.renamedDownloadsText(items) ?? ""
    case .made(let record): return Self.madeText(record.url)
    case .plugin(let notice): return Self.pluginLabel(notice.plugin) + " " + Self.pluginText(notice)
    }
  }

  static func madeText(_ url: URL) -> String {
    let name = NameDirection.isolated(url.lastPathComponent)
    let folder = NameDirection.isolated(url.deletingLastPathComponent().lastPathComponent)
    return String(localized: "“\(name)” was created in “\(folder)”.")
  }

  /// Who sent a plugin's notice, in the app's words. The plugin chooses its
  /// name and its text, never this label.
  static func pluginLabel(_ name: String) -> String {
    String(localized: "Plugin “\(NameDirection.isolated(name))”")
  }

  /// The plugin's own words, isolated: whatever direction marks they hold,
  /// they cannot move the label around them.
  static func pluginText(_ notice: PluginNotice) -> String {
    "\u{2068}\(notice.title): \(notice.body)\u{2069}"
  }

  /// The sentence for downloads that gave items new names, nil when none
  /// had to: the user finds `report 2.pdf` and should learn why.
  static func renamedDownloadsText(_ renamed: [RenamedItem]) -> String? {
    guard let first = renamed.first else { return nil }
    let original = NameDirection.isolated(first.original)
    let local = NameDirection.isolated(first.local)
    guard renamed.count > 1 else {
      let keptBy = NameDirection.isolated(first.keptBy)
      return String(
        localized:
          "“\(original)” was copied as “\(local)”: on a Mac its name and “\(keptBy)” are one name."
      )
    }
    return String(
      localized:
        "Items were copied under new names (\(renamed.count)) because on a Mac their names match other items in the same folder, for example “\(original)” as “\(local)”."
    )
  }
}

/// A window's notices: one queue per level, oldest first. The window shows
/// the front of each queue, warnings above information, with the number
/// waiting behind it; closing it brings up the next of that level.
struct WindowNotices: Equatable {
  /// What the window draws for one level.
  struct Stack: Equatable, Identifiable {
    let level: NoticeLevel
    let shown: WindowNotice
    /// The shown notice and those waiting behind it.
    let count: Int

    var id: NoticeLevel { level }
  }

  private var queues: [NoticeLevel: [WindowNotice]] = [:]

  var isEmpty: Bool { queues.values.allSatisfy(\.isEmpty) }

  /// One stack per level that has notices, the most important first.
  var stacks: [Stack] {
    NoticeLevel.allCases.sorted(by: >).compactMap { level in
      guard let queue = queues[level], let front = queue.first else { return nil }
      return Stack(level: level, shown: front, count: queue.count)
    }
  }

  /// The text the window shows for `level`, nil when it has no such notice.
  func shownText(_ level: NoticeLevel) -> String? { queues[level]?.first?.text }

  /// A text that already shows or waits at that level is not added again:
  /// the same sentence twice says nothing new, and a folder revisited or a
  /// plugin repeating itself would only grow the count.
  mutating func post(_ text: String, level: NoticeLevel) {
    let notice = WindowNotice(level: level, content: .text(text))
    guard queues[level]?.contains(notice) != true else { return }
    append(notice)
  }

  /// A plugin's notice, at the level it asked for; the same notice twice is one.
  mutating func post(_ notice: PluginNotice) {
    let posted = WindowNotice(level: notice.level, content: .plugin(notice))
    guard queues[notice.level]?.contains(posted) != true else { return }
    append(posted)
  }

  mutating func post(made record: CreatedRecord) {
    append(WindowNotice(level: .info, content: .made(record)))
  }

  /// Takes away the notices about made items that `matches` picks: undone, or
  /// shown long enough.
  mutating func removeMade(where matches: (CreatedRecord) -> Bool) {
    queues[.info]?.removeAll { notice in
      if case .made(let record) = notice.content { return matches(record) }
      return false
    }
  }

  /// Information: nothing went wrong, the items are all there.
  mutating func postRenamedDownloads(_ items: [RenamedItem]) {
    guard !items.isEmpty else { return }
    let queue = queues[.info] ?? []
    let earlier = queue.firstIndex { notice in
      if case .renamedDownloads = notice.content { return true }
      return false
    }
    guard let earlier, case .renamedDownloads(let known) = queue[earlier].content else {
      append(WindowNotice(level: .info, content: .renamedDownloads(items)))
      return
    }
    queues[.info]?[earlier].content = .renamedDownloads(known + items)
  }

  /// Removes the shown notice of `level`; the next one of that level shows.
  mutating func dismiss(_ level: NoticeLevel) {
    guard queues[level]?.isEmpty == false else { return }
    queues[level]?.removeFirst()
  }

  private mutating func append(_ notice: WindowNotice) {
    queues[notice.level, default: []].append(notice)
  }
}
