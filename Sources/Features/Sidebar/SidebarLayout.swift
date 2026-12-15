import Foundation

/// The roots of the sidebar's single tree. Their order and visibility are the
/// user's (Settings ▸ Sidebar, drag to reorder); disks and cloud providers
/// come and go, so they are placed and hidden as groups.
enum SidebarItem: String, CaseIterable, Identifiable {
  case favorites, home, disk, applications, cloud, externalDisks, recents, shared, airDrop, network,
    tags, bin

  var id: String { rawValue }

  var title: String {
    switch self {
    case .favorites: return String(localized: "Favorites")
    case .home: return String(localized: "Home")
    case .disk: return String(localized: "Startup Disk")
    case .applications: return String(localized: "Applications")
    case .cloud: return String(localized: "Cloud")
    case .externalDisks: return String(localized: "External Disks")
    case .recents: return String(localized: "Recents")
    case .shared: return String(localized: "Shared")
    case .airDrop: return String(localized: "AirDrop")
    case .network: return String(localized: "Network")
    case .tags: return String(localized: "Tags")
    case .bin: return String(localized: "Bin")
    }
  }

  var symbol: String {
    switch self {
    case .favorites: return "star.fill"
    case .home: return "house"
    case .disk: return "internaldrive"
    case .applications: return "square.grid.2x2"
    case .cloud: return "icloud"
    case .externalDisks: return "externaldrive"
    case .recents: return "clock"
    case .shared: return "person.2"
    case .airDrop: return "dot.radiowaves.left.and.right"
    case .network: return "network"
    case .tags: return "tag"
    case .bin: return "trash"
    }
  }

  /// A group of links (grey label), not a place with files.
  var isGroup: Bool { self == .favorites || self == .network || self == .tags }

  static let defaultOrder: [SidebarItem] = [
    .favorites, .home, .disk, .applications, .cloud, .externalDisks,
    .recents, .shared, .airDrop, .network, .tags, .bin,
  ]
  static let hiddenByDefault: Set<SidebarItem> = [.applications]
}

/// Order and visibility as two settings ("favorites,home,…" and
/// "applications"): pure, so the rules are tested without a view.
enum SidebarLayout {
  /// The stored order with unknown names dropped and new items appended where the default puts them.
  static func order(from setting: String) -> [SidebarItem] {
    var result: [SidebarItem] = []
    for name in setting.split(separator: ",") {
      if let item = SidebarItem(rawValue: String(name)), !result.contains(item) {
        result.append(item)
      }
    }
    for item in SidebarItem.defaultOrder where !result.contains(item) {
      let anchor = SidebarItem.defaultOrder.prefix { $0 != item }.last { result.contains($0) }
      let index = anchor.flatMap { result.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
      result.insert(item, at: index)
    }
    return result
  }

  static func orderSetting(_ order: [SidebarItem]) -> String {
    order.map(\.rawValue).joined(separator: ",")
  }

  static func hidden(from setting: String?) -> Set<SidebarItem> {
    guard let setting else { return SidebarItem.hiddenByDefault }
    return Set(setting.split(separator: ",").compactMap { SidebarItem(rawValue: String($0)) })
  }

  static func hiddenSetting(_ hidden: Set<SidebarItem>) -> String {
    hidden.map(\.rawValue).sorted().joined(separator: ",")
  }

  /// The roots the sidebar draws, in order.
  static func visible(order: String, hidden: String?) -> [SidebarItem] {
    let hiddenItems = self.hidden(from: hidden)
    return self.order(from: order).filter { !hiddenItems.contains($0) }
  }
}
