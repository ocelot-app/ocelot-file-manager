import AppKit
import XCTest

/// New Document: built-in types, the Office Open XML packages and
/// the user templates folder.
final class DocumentTemplatesTests: XCTestCase {
  var sandbox: Sandbox!
  let ops = FileOperations()

  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  // MARK: Built-in types

  func testEachKindGetsItsDefaultNameThenKeepBothNumbering() throws {
    for kind in DocumentKind.allCases {
      let first = try ops.createDocument(kind, in: sandbox.root)
      let second = try ops.createDocument(kind, in: sandbox.root)
      let untitled = String(localized: "Untitled")
      XCTAssertEqual(first.lastPathComponent, "\(untitled).\(kind.fileExtension)")
      XCTAssertEqual(second.lastPathComponent, "\(untitled) 2.\(kind.fileExtension)")
    }
    let text = sandbox.root.appendingPathComponent(DocumentKind.text.defaultFileName)
    XCTAssertEqual(try Data(contentsOf: text).count, 0, "a text document starts empty")
  }

  func testCreateFileValidatesTheNameAndNeverOverwrites() throws {
    let existing = try sandbox.file("note.txt", bytes: 3)
    let made = try ops.createFile(in: sandbox.root, name: "note.txt", contents: Data("new".utf8))
    XCTAssertEqual(made.lastPathComponent, "note 2.txt")
    XCTAssertEqual(try Data(contentsOf: existing).count, 3, "the existing file is untouched")
    for bad in ["", " padded", "a/b", ".", ".."] {
      XCTAssertThrowsError(
        try ops.createFile(in: sandbox.root, name: bad, contents: Data()), "\(bad) must be refused")
    }
  }

  func testTheRichTextDocumentParses() throws {
    let url = try ops.createDocument(.richText, in: sandbox.root)
    let text = try NSAttributedString(
      url: url, options: [.documentType: NSAttributedString.DocumentType.rtf],
      documentAttributes: nil)
    XCTAssertEqual(text.string.trimmingCharacters(in: .whitespacesAndNewlines), "")
  }

  func testPackagesAreValidZipsWithMatchingContentTypes() throws {
    let mainTypes: [DocumentKind: (part: String, type: String)] = [
      .docx: ("/word/document.xml", "wordprocessingml.document.main+xml"),
      .xlsx: ("/xl/workbook.xml", "spreadsheetml.sheet.main+xml"),
      .pptx: ("/ppt/presentation.xml", "presentationml.presentation.main+xml"),
    ]
    for (kind, main) in mainTypes {
      let parts = try extractedParts(of: try ops.createDocument(kind, in: sandbox.root))
      let types = try XMLDocument(data: try XCTUnwrap(parts["[Content_Types].xml"]))
      let overrides = try types.nodes(forXPath: "//*[local-name()='Override']").compactMap {
        node -> (String, String)? in
        guard let element = node as? XMLElement,
          let part = element.attribute(forName: "PartName")?.stringValue,
          let type = element.attribute(forName: "ContentType")?.stringValue
        else { return nil }
        return (part, type)
      }
      let declared = Dictionary(uniqueKeysWithValues: overrides)
      XCTAssertEqual(
        declared[main.part], "application/vnd.openxmlformats-officedocument.\(main.type)", "\(kind)"
      )
      for (path, data) in parts {
        XCTAssertNoThrow(try XMLDocument(data: data), "\(kind): \(path) is well-formed XML")
        let isDeclaredByDefault = path.hasSuffix(".rels") || path == "[Content_Types].xml"
        XCTAssertTrue(
          isDeclaredByDefault || declared["/\(path)"] != nil, "\(kind): \(path) has a content type")
      }
      for part in declared.keys {
        XCTAssertNotNil(parts[String(part.dropFirst())], "\(kind): \(part) is declared but missing")
      }
      try assertRelationshipTargetsExist(parts, kind: kind)
    }
  }

  /// Every relationship points at a part that is in the package (a missing part triggers the apps' "repair" prompt).
  private func assertRelationshipTargetsExist(_ parts: [String: Data], kind: DocumentKind) throws {
    for (path, data) in parts where path.hasSuffix(".rels") {
      let sourceFolder = URL(fileURLWithPath: "/" + path).deletingLastPathComponent()
        .deletingLastPathComponent()
      let rels = try XMLDocument(data: data).nodes(forXPath: "//*[local-name()='Relationship']")
      XCTAssertFalse(rels.isEmpty, "\(kind): \(path) relates nothing")
      for case let rel as XMLElement in rels {
        let target = try XCTUnwrap(rel.attribute(forName: "Target")?.stringValue)
        let resolved = sourceFolder.appendingPathComponent(target).standardizedFileURL.path
        XCTAssertNotNil(
          parts[String(resolved.dropFirst())], "\(kind): \(path) → \(target) is missing")
      }
    }
  }

  private func extractedParts(of package: URL) throws -> [String: Data] {
    let reader = try ZipReader(fileURL: package)
    var parts: [String: Data] = [:]
    for entry in try reader.readEntries() where !entry.isDirectory {
      let out = sandbox.root.appendingPathComponent(UUID().uuidString)
      try reader.extract(entry, to: out, password: nil) { _ in }  // checks the CRC
      parts[entry.path] = try Data(contentsOf: out)
    }
    return parts
  }

  // MARK: Zip writer

  func testZipWriterIsReproducibleAndRefusesEscapingPaths() throws {
    let entries = [ZipWriter.Entry(path: "a/b.txt", data: Data("x".utf8))]
    XCTAssertEqual(
      try ZipWriter.archive(entries), try ZipWriter.archive(entries), "fixed dates: same bytes")
    for bad in ["", "/abs", "../up", "a/../../b"] {
      XCTAssertThrowsError(try ZipWriter.archive([ZipWriter.Entry(path: bad, data: Data())])) {
        error in
        XCTAssertEqual(error as? ZipWriter.WriteError, .badPath(bad))
      }
    }
  }

  // MARK: Templates folder

  func testTemplatesAreListedSortedVisibleAndValid() throws {
    let folder = try sandbox.dir("Templates")
    try sandbox.file("file10.txt", in: folder)
    try sandbox.file("file2.txt", in: folder)
    try sandbox.file(".hidden", in: folder)
    try sandbox.dir("Project Skeleton", in: folder)
    let listing = DocumentTemplates.listTemplates(in: folder)
    XCTAssertEqual(
      listing.templates.map(\.lastPathComponent), ["file2.txt", "file10.txt", "Project Skeleton"])
    XCTAssertFalse(listing.isTruncated)
    XCTAssertEqual(
      DocumentTemplates.listTemplates(in: sandbox.root.appendingPathComponent("missing")).templates,
      [])
  }

  func testTheTemplateListIsCapped() throws {
    let folder = try sandbox.dir("Templates")
    for index in 0..<(DocumentTemplates.maxListedTemplates + 5) {
      try sandbox.file("t\(index).txt", in: folder)
    }
    let listing = DocumentTemplates.listTemplates(in: folder)
    XCTAssertEqual(listing.templates.count, DocumentTemplates.maxListedTemplates)
    XCTAssertTrue(listing.isTruncated)
  }

  func testATemplateFolderReachedThroughALinkIsListedAtTheLinkPath() throws {
    let real = try sandbox.dir("RealTemplates")
    try sandbox.file("memo.txt", in: real)
    let link = sandbox.root.appendingPathComponent("Templates")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
    XCTAssertEqual(
      DocumentTemplates.listTemplates(in: link).templates.map(\.path),
      [link.appendingPathComponent("memo.txt").path])
  }

  func testASymlinkTemplateIsCopiedAsTheLink() throws {
    let folder = try sandbox.dir("Templates")
    let target = try sandbox.file("secret.txt", bytes: 4)
    let template = folder.appendingPathComponent("shortcut")
    try FileManager.default.createSymbolicLink(at: template, withDestinationURL: target)
    let destination = try sandbox.dir("dest")
    let copied = try XCTUnwrap(ops.copy([template], into: destination).first)
    let values = try copied.resourceValues(forKeys: [.isSymbolicLinkKey])
    XCTAssertEqual(values.isSymbolicLink, true, "the link itself is copied, not its target")
    XCTAssertEqual(
      try FileManager.default.destinationOfSymbolicLink(atPath: copied.path), target.path)
  }
}

extension FileOperations {
  /// An empty document of `kind` under its default name, as New Document makes it.
  fileprivate func createDocument(_ kind: DocumentKind, in dir: URL) throws -> URL {
    try createFile(
      in: dir, name: kind.defaultFileName, contents: DocumentTemplates.contents(of: kind))
  }
}
