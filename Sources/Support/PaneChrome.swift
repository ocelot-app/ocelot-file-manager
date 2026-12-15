import CoreGraphics

/// Sizes shared by the bars that sit side by side above the file area, so
/// their bottom dividers line up: the Properties title bar is exactly as tall
/// as the path bar.
enum PaneChrome {
  /// The path bar's natural height (its 16 pt icon buttons plus their hover padding).
  static let barHeight: CGFloat = 34
}
