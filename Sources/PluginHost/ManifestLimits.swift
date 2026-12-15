import Foundation

/// What a manifest may declare. Everything here ends up in menus, the
/// toolbar palette, column headers and toasts, which are rebuilt whenever the
/// catalog changes: a manifest within the 1 MB file cap could otherwise put
/// thousands of items or megabyte titles there.
enum ManifestLimits {
  /// A menu title, a column header, a plugin name.
  static let maxTitleLength = 128
  static let maxVersionLength = 64
  static let maxCommands = 64
  static let maxColumns = 16
  /// URL schemes and type identifiers an availability rule may list.
  static let maxRuleEntries = 32
  static let maxRuleEntryLength = 255
  /// Points: narrower is unreadable, wider than any window.
  static let columnWidths: ClosedRange<Double> = 20...1_000

  /// Nil when the manifest stays within every limit; otherwise the reason.
  static func violation(in manifest: PluginManifest) -> String? {
    if manifest.name.count > maxTitleLength {
      return "name longer than \(maxTitleLength) characters"
    }
    if manifest.version.count > maxVersionLength {
      return "version longer than \(maxVersionLength) characters"
    }
    if manifest.commands.count > maxCommands { return "more than \(maxCommands) commands" }
    if manifest.columns.count > maxColumns { return "more than \(maxColumns) columns" }
    for command in manifest.commands {
      if let reason = violation(in: command) { return "command \(command.id.rawValue): \(reason)" }
    }
    for column in manifest.columns {
      if column.title.count > maxTitleLength {
        return "column \(column.id.rawValue): title longer than \(maxTitleLength) characters"
      }
      guard column.width.isFinite, columnWidths.contains(column.width) else {
        return
          "column \(column.id.rawValue): width must be \(Int(columnWidths.lowerBound))…\(Int(columnWidths.upperBound))"
      }
    }
    return nil
  }

  private static func violation(in command: CommandDescriptor) -> String? {
    if command.title.count > maxTitleLength {
      return "title longer than \(maxTitleLength) characters"
    }
    for list in [command.availability.schemes, command.availability.utTypes].compactMap({ $0 }) {
      if list.count > maxRuleEntries { return "more than \(maxRuleEntries) schemes or types" }
      if list.contains(where: { $0.count > maxRuleEntryLength }) {
        return "a scheme or type longer than \(maxRuleEntryLength) characters"
      }
    }
    return nil
  }
}
