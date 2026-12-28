import SwiftUI

/// A window's notices above its tabs: one banner per level, warnings first.
struct NoticeBannersView: View {
  let window: WindowState

  var body: some View {
    ForEach(window.notices.stacks) { stack in
      NoticeBannerView(stack: stack, show: { window.showMade($0) }) {
        window.dismissNotice(stack.level)
      }
      Divider()
    }
  }
}

/// One level's shown notice, how many there are when more than one, and its close button.
struct NoticeBannerView: View {
  let stack: WindowNotices.Stack
  var show: (CreatedRecord) -> Void = { _ in }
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
  /// As tall as a small button, so a notice with Show and one without are one height.
  private static let closeButtonSide: CGFloat = 20
  private static let closeSymbolSize: CGFloat = 10

  var body: some View {
    HStack {
      Image(systemName: symbol).foregroundStyle(tint)
      message.font(.callout).lineLimit(Self.maxTextLines)
      Spacer()
      if stack.count > 1 {
        Text(stack.count, format: .number)
          .font(.caption.monospacedDigit())
          .padding(.horizontal, Self.badgeHorizontalPadding)
          .padding(.vertical, Self.badgeVerticalPadding)
          .background(tint.opacity(Self.badgeOpacity), in: Capsule())
      }
      if case .made(let record) = stack.shown.content {
        Button("Show") { show(record) }.controlSize(.small)
      }
      closeButton
    }
    .padding(.horizontal, Self.horizontalPadding).padding(.vertical, Self.verticalPadding)
    .background(tint.opacity(Self.backgroundOpacity))
  }

  /// A cross, not a word: closing a notice decides nothing, so it must not
  /// look like an answer next to Show.
  private var closeButton: some View {
    Button(action: dismiss) {
      Image(systemName: "xmark")
        .font(.system(size: Self.closeSymbolSize, weight: .bold))
        .frame(width: Self.closeButtonSide, height: Self.closeButtonSide)
    }
    .buttonStyle(CloseButtonStyle())
    .help("Close")
    .accessibilityLabel("Close")
  }

  /// A plugin's notice opens with the app's label naming the plugin, in bold.
  private var message: Text {
    guard case .plugin(let notice) = stack.shown.content else { return Text(stack.shown.text) }
    return Text(WindowNotice.pluginLabel(notice.plugin)).bold() + Text(verbatim: " ")
      + Text(WindowNotice.pluginText(notice))
  }

  /// Plugins have the symbol Settings ▸ Plugins shows; the colour still says the level.
  private var symbol: String {
    if case .plugin = stack.shown.content { return "puzzlepiece.extension" }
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
