import XCTest

final class CommandTypesTests: XCTestCase {
  let text = makeItem("a.txt", type: "public.plain-text")
  let image = makeItem("b.png", type: "public.png")
  let folder = makeItem("dir", isDirectory: true, type: "public.folder")
  let remote = makeItem("r.txt", type: "public.plain-text", scheme: "sftp")

  func testSelectionCountBounds() {
    let rule = AvailabilityRule(minSelection: 1, maxSelection: 2)
    XCTAssertFalse(rule.allows(selection: [], directoryWritable: true))
    XCTAssertTrue(rule.allows(selection: [text], directoryWritable: true))
    XCTAssertTrue(rule.allows(selection: [text, image], directoryWritable: true))
    XCTAssertFalse(rule.allows(selection: [text, image, folder], directoryWritable: true))
    XCTAssertTrue(AvailabilityRule(minSelection: 0).allows(selection: [], directoryWritable: false))
  }

  func testSchemesAndWritableDirectory() {
    let local = AvailabilityRule(schemes: ["file"])
    XCTAssertTrue(local.allows(selection: [text], directoryWritable: true))
    XCTAssertFalse(local.allows(selection: [text, remote], directoryWritable: true))
    let writable = AvailabilityRule(requiresWritableDirectory: true)
    XCTAssertFalse(writable.allows(selection: [text], directoryWritable: false))
    XCTAssertTrue(writable.allows(selection: [text], directoryWritable: true))
  }

  func testUTTypeConformanceMatchesAnySelectedItem() {
    let images = AvailabilityRule(utTypes: ["public.image"])
    XCTAssertTrue(
      images.allows(selection: [text, image], directoryWritable: true),
      "png conforms to public.image")
    XCTAssertFalse(images.allows(selection: [text, folder], directoryWritable: true))
    let bogus = AvailabilityRule(utTypes: ["dev.ocelot.nonexistent-type"])
    XCTAssertFalse(bogus.allows(selection: [text], directoryWritable: true))
  }

  func testLenientDecodingFillsDefaults() throws {
    let json = Data(
      #"{"id":"x.go","title":"Go","availability":{"minSelection":0,"schemes":["file"]}}"#.utf8)
    let descriptor = try JSONDecoder().decode(CommandDescriptor.self, from: json)
    XCTAssertEqual(descriptor.placement, .contextMenu)
    XCTAssertEqual(descriptor.availability.minSelection, 0)
    XCTAssertNil(descriptor.availability.maxSelection)
    XCTAssertEqual(descriptor.availability.schemes, ["file"])
    XCTAssertFalse(descriptor.availability.requiresWritableDirectory)
  }

  func testTabMenuPlacementAndContextSurface() throws {
    let json = Data(
      #"{"id":"x.tab","title":"Tab Thing","placement":"tabMenu","availability":{"minSelection":0}}"#
        .utf8)
    let descriptor = try JSONDecoder().decode(CommandDescriptor.self, from: json)
    XCTAssertEqual(descriptor.placement, .tabMenu)
    XCTAssertEqual(
      descriptor.section, .extensions, "plugins always render under Extensions, on every surface")

    // A payload without `surface` decodes; new one round-trips.
    let legacy = Data(#"{"selectionPaths":["/a"],"directoryPath":"/","paneID":"p"}"#.utf8)
    XCTAssertEqual(try JSONDecoder().decode(CommandContext.self, from: legacy).surface, .selection)
    let tab = CommandContext(
      selectionPaths: [], directoryPath: "/Users/x", paneID: "p", surface: .tab)
    let data = try JSONEncoder().encode(tab)
    XCTAssertTrue(String(decoding: data, as: UTF8.self).contains(#""surface":"tab""#))
    XCTAssertEqual(try JSONDecoder().decode(CommandContext.self, from: data), tab)
  }

  func testCommandDescriptorSectionIsNotManifestControlled() throws {
    let json = Data(#"{"id":"x","title":"X","section":"primary"}"#.utf8)
    let d = try JSONDecoder().decode(CommandDescriptor.self, from: json)
    XCTAssertEqual(d.section, .extensions, "plugins cannot inject into built-in sections")
    XCTAssertEqual(
      CommandDescriptor(id: CommandID("y"), title: "Y", section: .primary).section, .primary)
  }
}
