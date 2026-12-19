import Foundation
import UniformTypeIdentifiers

public struct CommandID: RawRepresentable, Hashable, Codable, Sendable {
  public let rawValue: String
  public init(rawValue: String) { self.rawValue = rawValue }
  public init(_ rawValue: String) { self.rawValue = rawValue }
}

public enum CommandPlacement: String, Codable, Sendable {
  case contextMenu  // selection / empty-area context menu (section decides where)
  case pluginsMenu  // top-level Plugins menu
  // right-click on a tab: the subject is the tab's folder, selection is empty
  case tabMenu
  case menuBar  // built-ins only: the app's own menus (a manifest asking for it gets `pluginsMenu`)
}

/// Which UI surface invoked a command; tells a plugin what `CommandContext`
/// describes (a selection, or a tab whose folder is `directoryPath`).
public enum CommandSurface: String, Codable, Sendable {
  case selection, tab
}

/// Context-menu section, in render order. Plugins always land in `.extensions`.
/// `.create` holds the commands that make a new item from the selection
/// (archives, aliases), apart from the ways to open it.
public enum CommandSection: String, Codable, Sendable, CaseIterable {
  case primary, create, favorites, clipboard, destructive, info, extensions
}

/// Declarative availability. The HOST evaluates this — a plugin is never
/// called during menu validation, so a hung plugin cannot hang right-click.
public struct AvailabilityRule: Codable, Sendable, Equatable {
  public var minSelection: Int
  public var maxSelection: Int?
  public var schemes: [String]?  // nil → any provider
  public var utTypes: [String]?  // ≥1 selected item conforms to one of these
  public var requiresWritableDirectory: Bool

  public init(
    minSelection: Int = 1,
    maxSelection: Int? = nil,
    schemes: [String]? = nil,
    utTypes: [String]? = nil,
    requiresWritableDirectory: Bool = false
  ) {
    self.minSelection = minSelection
    self.maxSelection = maxSelection
    self.schemes = schemes
    self.utTypes = utTypes
    self.requiresWritableDirectory = requiresWritableDirectory
  }

  // Manifests may omit any key; synthesized Decodable would reject that.
  private enum CodingKeys: String, CodingKey {
    case minSelection, maxSelection, schemes, utTypes, requiresWritableDirectory
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    minSelection = try c.decodeIfPresent(Int.self, forKey: .minSelection) ?? 1
    maxSelection = try c.decodeIfPresent(Int.self, forKey: .maxSelection)
    schemes = try c.decodeIfPresent([String].self, forKey: .schemes)
    utTypes = try c.decodeIfPresent([String].self, forKey: .utTypes)
    requiresWritableDirectory =
      try c.decodeIfPresent(Bool.self, forKey: .requiresWritableDirectory) ?? false
  }

  public func allows(selection: [FileItem], directoryWritable: Bool) -> Bool {
    guard selection.count >= minSelection else { return false }
    if let maxSelection, selection.count > maxSelection { return false }
    if requiresWritableDirectory && !directoryWritable { return false }
    if let schemes {
      guard selection.allSatisfy({ schemes.contains($0.url.scheme ?? "file") })
      else { return false }
    }
    if let utTypes {
      // Menus re-evaluate this on every render; a Select All of 30 000 files
      // holds a few distinct types, so each is checked once.
      let wanted = utTypes.compactMap { UTType($0) }
      let present = Set(selection.compactMap(\.contentTypeIdentifier))
      let hit = present.contains { identifier in
        guard let itemType = UTType(identifier) else { return false }
        return wanted.contains { itemType.conforms(to: $0) }
      }
      guard hit else { return false }
    }
    return true
  }
}

public struct CommandDescriptor: Codable, Sendable, Equatable {
  public var id: CommandID
  public var title: String
  public var placement: CommandPlacement
  public var section: CommandSection
  public var availability: AvailabilityRule

  public init(
    id: CommandID, title: String,
    placement: CommandPlacement = .contextMenu,
    section: CommandSection = .extensions,
    availability: AvailabilityRule = AvailabilityRule()
  ) {
    self.id = id
    self.title = title
    self.placement = placement
    self.section = section
    self.availability = availability
  }

  private enum CodingKeys: String, CodingKey { case id, title, placement, section, availability }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(CommandID.self, forKey: .id)
    title = try c.decode(String.self, forKey: .title)
    let requested = try c.decodeIfPresent(CommandPlacement.self, forKey: .placement) ?? .contextMenu
    placement = requested == .menuBar ? .pluginsMenu : requested
    // Manifests cannot choose a section: third-party commands always render under Extensions.
    section = .extensions
    availability =
      try c.decodeIfPresent(AvailabilityRule.self, forKey: .availability)
      ?? AvailabilityRule()
  }
}

/// Snapshot handed to a plugin on execution — plain data, no live model references.
public struct CommandContext: Codable, Sendable, Equatable {
  public var selectionPaths: [String]
  public var directoryPath: String
  public var paneID: String
  /// Absent in a payload → `.selection`.
  public var surface: CommandSurface

  public init(
    selectionPaths: [String], directoryPath: String, paneID: String,
    surface: CommandSurface = .selection
  ) {
    self.selectionPaths = selectionPaths
    self.directoryPath = directoryPath
    self.paneID = paneID
    self.surface = surface
  }

  private enum CodingKeys: String, CodingKey { case selectionPaths, directoryPath, paneID, surface }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    selectionPaths = try c.decode([String].self, forKey: .selectionPaths)
    directoryPath = try c.decode(String.self, forKey: .directoryPath)
    paneID = try c.decode(String.self, forKey: .paneID)
    surface = try c.decodeIfPresent(CommandSurface.self, forKey: .surface) ?? .selection
  }
}
