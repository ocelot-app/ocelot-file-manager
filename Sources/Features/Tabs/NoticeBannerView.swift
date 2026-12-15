import SwiftUI

/// A window's notices above its tabs: one banner per level, warnings first.
struct NoticeBannersView: View {
  let window: WindowState

  var body: some View {
    ForEach(window.notices.stacks) { stack in
      NoticeBannerView(stack: stack) { window.dismissNotice(stack.level) }
      Divider()
    }
  }
}

/// One level's shown notice, how many there are when more than one, and Dismiss.
struct NoticeBannerView: View {
  let stack: WindowNotices.Stack
  let dismiss: () -> Void

  /// A notice is a sentence or two; a plugin's long text must not push the files away.
  private static let maxTextLines = 2
  private static let horizontalPadding: CGFloat = 10
  private static let verticalPadding: CGFloat = 6
  /// Faint enough to sit above the file list without competing with it.
  private static let backgroundOpacity = 0.12
  /// The count sits in a pill a little darker than the banner, so it reads as a badge.
  private static let badgeOpacity = 0.24
  private static let badgeHorizontalPadding: CGFloat = 6
  private static let badgeVerticalPadding: CGFloat = 1

  var body: some View {
    HStack {
      Image(systemName: symbol).foregroundStyle(tint)
      Text(stack.shown.text).font(.callout).lineLimit(Self.maxTextLines)
      Spacer()
      if stack.count > 1 {
        Text(stack.count, format: .number)
          .font(.caption.monospacedDigit())
          .padding(.horizontal, Self.badgeHorizontalPadding)
          .padding(.vertical, Self.badgeVerticalPadding)
          .background(tint.opacity(Self.badgeOpacity), in: Capsule())
      }
      Button("Dismiss", action: dismiss).controlSize(.small)
    }
    .padding(.horizontal, Self.horizontalPadding).padding(.vertical, Self.verticalPadding)
    .background(tint.opacity(Self.backgroundOpacity))
  }

  private var symbol: String {
    switch stack.level {
    case .warning: return "exclamationmark.triangle"
    case .info: return "info.circle"
    }
  }

  private var tint: Color {
    switch stack.level {
    case .warning: return .orange
    case .info: return .blue
    }
  }
}
