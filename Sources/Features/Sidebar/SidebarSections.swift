import Foundation

/// The sidebar's foldable sections and which of them are folded, kept as one
/// setting ("tags,network"): a section the user folds stays folded.
enum SidebarSections {
  /// The tree's group rows; other names from earlier layouts are ignored.
  enum Name: String, CaseIterable {
    case favorites, network, tags
  }

  /// Tags starts folded: the list can be long and is rarely the first thing wanted.
  static let defaultCollapsed = Name.tags.rawValue

  static func collapsed(in setting: String) -> Set<Name> {
    Set(setting.split(separator: ",").compactMap { Name(rawValue: String($0)) })
  }

  static func setting(_ section: Name, open: Bool, in setting: String) -> String {
    var folded = collapsed(in: setting)
    if open { folded.remove(section) } else { folded.insert(section) }
    return folded.map(\.rawValue).sorted().joined(separator: ",")
  }
}
