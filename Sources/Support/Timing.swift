import Foundation

/// UI delays shared across views, named so the numbers mean something.
enum Timing {
  /// A load shorter than this shows no spinner (no flicker on fast folders).
  static let spinnerDelay: Duration = .milliseconds(150)
  /// "Copied" feedback on a copy-path button.
  static let copiedFeedback: Duration = .seconds(1.2)
  /// The rename field selects the name stem after the field editor is attached.
  static let selectStemDelay: Duration = .milliseconds(60)
  /// A new file view takes the keyboard after the view it replaces is gone:
  /// AppKit gives the keyboard back to the window when that one leaves.
  static let keyboardSettleDelay: Duration = .milliseconds(60)
}
