import Foundation

/// How much a notice in a window matters. A warning says something did not
/// go as asked; everything else is information. Warnings are shown above.
public enum NoticeLevel: String, Sendable, Comparable, CaseIterable {
  case info
  case warning

  /// A plugin's level is free text: anything but "warning" is information.
  public init(pluginText: String?) {
    self = pluginText?.lowercased() == NoticeLevel.warning.rawValue ? .warning : .info
  }

  public static func < (lhs: NoticeLevel, rhs: NoticeLevel) -> Bool {
    lhs.importance < rhs.importance
  }

  private var importance: Int {
    switch self {
    case .info: return 0
    case .warning: return 1
    }
  }
}
