import SwiftUI

/// SF Symbols that name a side ("arrow.turn.left.up") are drawn as named in
/// every layout, and SwiftUI does not flip them; the "forward" and
/// "backward" ones flip by themselves. A sided symbol that stands for
/// reading order (Up goes back towards the start of the path) takes its
/// mirror image in a right-to-left layout.
enum DirectionalSymbol {
  private static let mirrored = ["arrow.turn.left.up": "arrow.turn.right.up"]

  static func name(_ symbol: String, in direction: LayoutDirection) -> String {
    direction == .rightToLeft ? mirrored[symbol] ?? symbol : symbol
  }
}
