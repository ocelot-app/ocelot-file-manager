import Foundation

/// One item of a batch: where it is and how its name splits.
public struct BatchRenameItem: Hashable, Sendable {
  public enum Kind: Hashable, Sendable {
    case file
    /// A folder's whole name is its stem: `Photos 2024.final` has no extension.
    case folder
    /// `.app`, `.rtfd`: named like a file, so the extension stays.
    case package
  }

  public let url: URL
  public let kind: Kind

  public init(url: URL, kind: Kind) {
    self.url = url
    self.kind = kind
  }

  public var name: String { url.lastPathComponent }
  /// The folder whose other names a new name must not take.
  public var parentPath: String { url.deletingLastPathComponent().path }

  /// The part rules change and the extension they leave alone.
  var splitName: (stem: String, ext: String) {
    KeepBothNamer.split(name, isDirectory: kind == .folder)
  }
}

/// The names already in one folder and how its volume compares them.
public struct BatchRenameFolder: Hashable, Sendable {
  public let names: [String]
  public let isCaseSensitive: Bool

  public init(names: [String], isCaseSensitive: Bool) {
    self.names = names
    self.isCaseSensitive = isCaseSensitive
  }

  /// Nothing known about the folder: no names, and case does not tell names
  /// apart (the default of APFS and HFS+), which flags the most collisions.
  public static let unknown = BatchRenameFolder(names: [], isCaseSensitive: false)

  /// Two names are one name on this volume when their keys are equal.
  func key(_ name: String) -> String {
    FileNameKey.key(name, caseSensitive: isCaseSensitive)
  }
}

/// Why a new name cannot be used. Any one of them keeps Rename disabled.
public enum BatchRenameIssue: Hashable, Sendable {
  case emptyName
  /// `/` separates folders in a path; Finder shows `:` as `/`.
  case forbiddenCharacter(String)
  /// Over `KeepBothNamer.maxNameBytes` bytes of UTF-8, counted in the
  /// composed form (NFC): Foundation hands names to the volume decomposed,
  /// and volumes take decomposed names well past 255 bytes, but never a
  /// composed one over it.
  case tooLong
  /// The item would become hidden; in a batch that is almost always a rule
  /// that emptied the name (`Photo.jpg` → `.jpg`).
  case leadingDot
  /// Another item of the batch gets the same name in the same folder.
  case duplicateInBatch
  /// An item that keeps its name already has this one.
  case existingItem

  public var message: String {
    switch self {
    case .emptyName: return String(localized: "The name is empty.")
    case .forbiddenCharacter(let character):
      return String(localized: "A name can’t contain “\(character)”.")
    case .tooLong: return String(localized: "The name is too long.")
    case .leadingDot: return String(localized: "A name starting with a dot would hide the item.")
    case .duplicateInBatch: return String(localized: "Another item would get the same name.")
    case .existingItem: return String(localized: "An item with this name already exists.")
    }
  }

  /// The problem with `name` on its own, before collisions. `stem` is what
  /// the rules left of the name: an emptied one with an extension still
  /// attached (`.jpg`) is an empty name. `oldName` tells whether a leading
  /// dot is new (a hidden item may stay hidden).
  static func of(_ name: String, stem: String, oldName: String) -> BatchRenameIssue? {
    if name.isEmpty || stem.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return .emptyName
    }
    for character in ["/", ":"] where name.contains(character) {
      return .forbiddenCharacter(character)
    }
    if name == "." || name == ".." { return .leadingDot }
    if name.hasPrefix("."), !oldName.hasPrefix(".") { return .leadingDot }
    if composedByteCount(name) > KeepBothNamer.maxNameBytes { return .tooLong }
    return nil
  }
}

/// The byte count of `name` in its composed form, the one the limit applies to.
func composedByteCount(_ name: String) -> Int {
  name.precomposedStringWithCanonicalMapping.utf8.count
}

extension BatchRenamePlanner {
  /// Ends every temporary name: visible, and the old name stays readable in
  /// front of it, so what a crash or a dropped share leaves behind explains itself.
  public static let temporarySuffix = ".ocelot-renaming"

  /// `<old name>.ocelot-renaming`, shortened at the end of the old name when
  /// the whole would pass the byte limit, numbered when `isTaken`. A dot-name
  /// loses its leading dots: a temporary name is never hidden.
  static func temporaryName(for oldName: String, isTaken: (String) -> Bool) -> String {
    let visible = String(oldName.drop { $0 == "." })
    let stem = visible.isEmpty ? "item" : visible
    var fitted = stem
    while composedByteCount(fitted + temporarySuffix) > KeepBothNamer.maxNameBytes {
      fitted.removeLast()
    }
    let base = fitted + temporarySuffix
    // KeepBothNamer works on URLs; only the last component matters here.
    let folder = URL(fileURLWithPath: "/", isDirectory: true)
    let unique = KeepBothNamer.uniqueURL(
      for: folder.appendingPathComponent(base), in: folder, isDirectory: false
    ) { isTaken($0.lastPathComponent) }
    return unique.lastPathComponent
  }

  /// The name a rule left, made usable the way the inline rename makes
  /// typed text usable: no spaces or line breaks at either end.
  static func joined(stem: String, ext: String) -> String {
    let name = ext.isEmpty ? stem : "\(stem).\(ext)"
    return name.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
