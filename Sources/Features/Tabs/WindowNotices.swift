import Foundation

/// One thing a window tells the user above its tabs.
struct WindowNotice: Equatable {
  enum Content: Equatable {
    case text(String)
    /// Items a download brought down under new names. A later download's
    /// items join this notice while it waits or shows: five copies are one
    /// sentence with one count, not five banners.
    case renamedDownloads([RenamedItem])
  }

  let level: NoticeLevel
  var content: Content

  var text: String {
    switch content {
    case .text(let text): return text
    case .renamedDownloads(let items): return Self.renamedDownloadsText(items) ?? ""
    }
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
/// waiting behind it; Dismiss brings up the next of that level.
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
