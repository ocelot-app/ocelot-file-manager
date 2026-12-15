import CoreGraphics

/// Rubber-band selection, the geometry and the rule for combining it with
/// what was selected before. MarqueeSelection draws and drives it.
enum Marquee {
  enum Mode: Equatable {
    /// A plain drag: the rectangle's items become the selection.
    case replace
    /// ⇧: the rectangle's items are added to what was selected.
    case extend
    /// ⌘: the rectangle's items flip, as ⌘-click flips one.
    case toggle

    init(command: Bool, shift: Bool) {
      if command {
        self = .toggle
      } else if shift {
        self = .extend
      } else {
        self = .replace
      }
    }
  }

  /// The rectangle between two points, whichever way the drag went. At
  /// least one point wide and high: an empty rectangle intersects nothing,
  /// and a drag straight down must still touch the cells it crosses.
  static func rect(from start: CGPoint, to end: CGPoint) -> CGRect {
    CGRect(
      x: min(start.x, end.x), y: min(start.y, end.y),
      width: max(abs(end.x - start.x), 1), height: max(abs(end.y - start.y), 1))
  }

  /// The items whose frames the rectangle touches.
  static func hits<ID: Hashable>(_ rect: CGRect, in frames: [ID: CGRect]) -> Set<ID> {
    var touched = Set<ID>()
    for (id, frame) in frames where rect.intersects(frame) {
      touched.insert(id)
    }
    return touched
  }

  static func selection<ID: Hashable>(base: Set<ID>, hits: Set<ID>, mode: Mode) -> Set<ID> {
    switch mode {
    case .replace: return hits
    case .extend: return base.union(hits)
    case .toggle: return base.symmetricDifference(hits)
    }
  }
}
