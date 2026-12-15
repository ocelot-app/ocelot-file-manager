import SwiftUI

/// How full a disk is, as a thin bar whose colour warns as it fills
/// (the sidebar's volumes, Properties of a volume).
struct CapacityBar: View {
  /// 0…1 of the capacity in use.
  let used: Double

  /// Past this the bar turns orange: time to make room.
  static let warningFraction = 0.75
  /// Past this it turns red: macOS itself starts to struggle near full.
  static let criticalFraction = 0.9
  /// A nearly empty disk still shows a sliver of bar.
  private static let minimumWidth: CGFloat = 3

  var body: some View {
    GeometryReader { geometry in
      ZStack(alignment: .leading) {
        Capsule().fill(Color.primary.opacity(0.12))
        Capsule()
          .fill(color)
          .frame(width: max(Self.minimumWidth, geometry.size.width * used))
      }
    }
  }

  private var color: Color {
    if used > Self.criticalFraction { return .red }
    return used > Self.warningFraction ? .orange : .accentColor
  }
}
