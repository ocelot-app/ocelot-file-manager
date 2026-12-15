import Foundation

/// The built-in "New ▸" document types. Every file is generated
/// here from text: no bundled binary templates, nothing opened or executed.
public enum DocumentKind: String, CaseIterable, Sendable {
  case text, markdown, richText, docx, xlsx, pptx

  public var fileExtension: String {
    switch self {
    case .text: return "txt"
    case .markdown: return "md"
    case .richText: return "rtf"
    case .docx: return "docx"
    case .xlsx: return "xlsx"
    case .pptx: return "pptx"
    }
  }

  /// "Untitled.docx"; KeepBoth numbering turns a taken name into "Untitled 2.docx".
  public var defaultFileName: String {
    "\(String(localized: "Untitled")).\(fileExtension)"
  }
}

public enum DocumentTemplates {
  /// The bytes of an empty document of `kind`.
  public static func contents(of kind: DocumentKind) throws -> Data {
    switch kind {
    case .text, .markdown: return Data()
    case .richText: return Data(emptyRTF.utf8)
    case .docx: return try ZipWriter.archive(OfficeDocumentParts.docx)
    case .xlsx: return try ZipWriter.archive(OfficeDocumentParts.xlsx)
    case .pptx: return try ZipWriter.archive(OfficeDocumentParts.pptx)
    }
  }

  /// One empty paragraph in Helvetica 12 pt: a blank page.
  static let emptyRTF =
    "{\\rtf1\\ansi\\ansicpg1252\\deff0{\\fonttbl{\\f0\\fswiss Helvetica;}}\\f0\\fs24\n}\n"

  // MARK: User templates

  /// More templates than this are not listed: the menu stays short and one
  /// directory listing stays cheap. "Open Templates Folder" manages the rest.
  public static let maxListedTemplates = 50

  public struct Listing: Equatable, Sendable {
    public var templates: [URL]
    /// The folder holds more usable entries than `maxListedTemplates`.
    public var isTruncated: Bool
  }

  /// `~/Library/Application Support/OcelotFM/Templates`.
  public static var defaultFolder: URL {
    PersistenceService.dataFolderURL.appendingPathComponent("Templates", isDirectory: true)
  }

  /// The visible entries of `folder`, sorted as the file list is, at most `limit`.
  /// Names that rename would refuse are skipped; a missing folder lists nothing.
  /// Blocking: call off the main actor.
  public static func listTemplates(in folder: URL, limit: Int = maxListedTemplates) -> Listing {
    let fm = FileManager.default
    guard
      let entries = try? fm.contentsOfDirectory(
        at: DirectoryLoader.enumerable(folder),
        includingPropertiesForKeys: nil,
        options: [.skipsHiddenFiles])
    else {
      return Listing(templates: [], isTruncated: false)
    }
    let usable =
      entries
      .map { entry in folder.appendingPathComponent(entry.lastPathComponent) }
      .filter { url in (try? FileOperations.validate(name: url.lastPathComponent)) != nil }
      .sorted { lhs, rhs in
        lhs.lastPathComponent.localizedStandardCompare(rhs.lastPathComponent) == .orderedAscending
      }
    return Listing(templates: Array(usable.prefix(limit)), isTruncated: usable.count > limit)
  }

  /// Creates the templates folder if needed and returns it. Blocking.
  public static func ensureFolder(_ folder: URL) throws -> URL {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }
}
