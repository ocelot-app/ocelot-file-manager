import Foundation

extension CommandID {
  static let openTemplatesFolder = CommandID("ocelot.file.new.openTemplatesFolder")

  /// "ocelot.file.new.docx" and so on: one command per built-in document type.
  static func newDocument(_ kind: DocumentKind) -> CommandID {
    CommandID("ocelot.file.new.\(kind.rawValue)")
  }
}

extension CommandRegistry {
  /// New ▸ writes into the folder: a ready pane outside an archive (the
  /// availability rule asks for a writable folder).
  static let canCreateDocument: PanePredicate = { ready($0) && !$0.isInsideArchive }

  static func newDocumentTitle(_ kind: DocumentKind) -> String {
    switch kind {
    case .text: return String(localized: "Text Document")
    case .markdown: return String(localized: "Markdown Document")
    case .richText: return String(localized: "Rich Text Document")
    case .docx: return String(localized: "Document (.docx)")
    case .xlsx: return String(localized: "Spreadsheet (.xlsx)")
    case .pptx: return String(localized: "Presentation (.pptx)")
    }
  }

  func registerNewDocument() {
    for kind in DocumentKind.allCases {
      let descriptor = CommandDescriptor(
        id: .newDocument(kind), title: Self.newDocumentTitle(kind),
        placement: .menuBar, availability: Rule.inWritableFolder)
      register(descriptor, enabled: Self.canCreateDocument) { _, pane in
        pane.createNewDocument(kind)
      }
    }
    register(
      Self.menuBar(.openTemplatesFolder, "Open Templates Folder"), enabled: { !$0.isEditingField },
      execute: { _, pane in pane.openTemplatesFolder() }
    )
  }
}
