import AppKit
import SwiftUI

/// What a sidebar symbol stands for; the palette colours it by that.
enum SidebarTint: CaseIterable {
  case favorites, bookmark, home, disk, applications, cloud, recents, shared, airDrop, network,
    tags, bin
  /// A device the network announces but nobody connected to: always grey.
  case nearby

  init(_ item: SidebarItem) {
    switch item {
    case .favorites: self = .favorites
    case .home: self = .home
    case .disk, .externalDisks: self = .disk
    case .applications: self = .applications
    case .cloud: self = .cloud
    case .recents: self = .recents
    case .shared: self = .shared
    case .airDrop: self = .airDrop
    case .network: self = .network
    case .tags: self = .tags
    case .bin: self = .bin
    }
  }
}

/// Sidebar icon colours: three styles, pastel by default. Coloured = soft pastel tones, one per kind of place; accent =
/// the system accent colour in two tones; monochrome = grey.
/// The Favorites star keeps its yellow in every style, so the group stays
/// easy to find, and the Trash its red: the one place where items go to
/// be deleted stands out, so a drop on it is never a surprise.
/// Favorites' bookmarks wear the system folder colour, as the folders in
/// the tree do.
@MainActor
enum SidebarPalette {
  enum Style: String, CaseIterable, Identifiable {
    case colored, accent, monochrome

    var id: String { rawValue }

    var title: String {
      switch self {
      case .colored: return String(localized: "Coloured")
      case .accent: return String(localized: "Accent Colour")
      case .monochrome: return String(localized: "Monochrome")
      }
    }
  }

  static func style(from setting: String) -> Style { Style(rawValue: setting) ?? .colored }

  static func color(for tint: SidebarTint, style: Style) -> Color {
    if tint == .favorites { return star }
    if tint == .bin { return bin }
    if tint == .nearby { return .secondary }
    switch style {
    case .colored: return pastel(tint)
    case .accent: return .accentColor
    case .monochrome: return .secondary
    }
  }

  private static let star = adaptive(light: 0xB58B22, dark: 0xEBCB7A)
  private static let bin = adaptive(light: 0xBF4A40, dark: 0xEE8C82)
  /// A folder icon looks the same in both appearances, so its colour has no twin.
  private static let folder = Color(nsColor: FolderIconColor.current ?? rgb(macFolderBlue))
  /// The stock folder colour, for a system that hands back no folder icon.
  private static let macFolderBlue: UInt32 = 0x59BBE8

  /// Each tone has a darker twin for the light appearance: a pastel on a
  /// light sidebar falls below readable contrast.
  private static func pastel(_ tint: SidebarTint) -> Color {
    switch tint {
    case .home: return adaptive(light: 0x4A72B8, dark: 0x7AA7E8)
    case .bookmark: return folder
    case .disk: return adaptive(light: 0x6B7480, dark: 0x9AA3AE)
    case .applications: return adaptive(light: 0xA85A72, dark: 0xE3A0B5)
    // The iCloud symbol stands for an Apple service; the system draws it in
    // the accent colour, so it is never given a tone of our own.
    case .cloud: return .accentColor
    case .recents: return adaptive(light: 0xB06A2E, dark: 0xE8A86B)
    case .shared: return adaptive(light: 0x4F8F5C, dark: 0x8FC79A)
    case .airDrop: return adaptive(light: 0x6F63B5, dark: 0xA79CE3)
    case .network: return adaptive(light: 0x4E8577, dark: 0x7FB3A6)
    case .tags: return adaptive(light: 0x787878, dark: 0xA8A8A8)
    case .favorites, .bin, .nearby: return .secondary  // fixed colours, above
    }
  }

  private static func adaptive(light: UInt32, dark: UInt32) -> Color {
    Color(
      nsColor: NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return rgb(isDark ? dark : light)
      })
  }

  private static func rgb(_ hex: UInt32) -> NSColor {
    let channelMax: CGFloat = 255
    return NSColor(
      srgbRed: CGFloat((hex >> 16) & 0xFF) / channelMax,
      green: CGFloat((hex >> 8) & 0xFF) / channelMax,
      blue: CGFloat(hex & 0xFF) / channelMax, alpha: 1)
  }
}

private struct SidebarIconStyleKey: EnvironmentKey {
  static let defaultValue = SidebarPalette.Style.colored
}

extension EnvironmentValues {
  var sidebarIconStyle: SidebarPalette.Style {
    get { self[SidebarIconStyleKey.self] }
    set { self[SidebarIconStyleKey.self] = newValue }
  }
}
