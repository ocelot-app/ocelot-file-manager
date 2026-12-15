import Foundation

enum ViewMode: String, CaseIterable, Codable, Sendable {
  case gridSmall, gridMedium, gridLarge, list, gallery

  var isGrid: Bool {
    switch self {
    case .gridSmall, .gridMedium, .gridLarge: return true
    case .list, .gallery: return false
    }
  }

  /// Icon side the mode starts with; zoom adjusts it afterwards.
  var defaultIconSide: CGFloat {
    switch self {
    case .gridSmall: return 48
    case .gridMedium: return 80
    case .gridLarge: return 128
    case .list, .gallery: return 64
    }
  }

  static let minIconSide: CGFloat = 32
  static let maxIconSide: CGFloat = 256
  static let zoomStep: CGFloat = 16
}
