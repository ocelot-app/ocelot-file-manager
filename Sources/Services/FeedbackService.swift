import AppKit

/// Non-visual user feedback. AppKit stays behind this adapter.
@MainActor
enum FeedbackService {
  static func beep() { NSSound.beep() }
}
