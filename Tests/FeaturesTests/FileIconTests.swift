import AppKit
import UniformTypeIdentifiers
import XCTest

/// Custom icons through NSWorkspace and the file-type icons,
/// headless, in the sandbox.
@MainActor
final class FileIconTests: XCTestCase {
  var harness: PaneHarness!
  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() { harness.tearDown() }

  private func pngData(_ red: CGFloat) throws -> Data {
    let image = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
      NSColor(red: red, green: 0.2, blue: 0.4, alpha: 1).setFill()
      rect.fill()
      return true
    }
    let tiff = try XCTUnwrap(image.tiffRepresentation)
    return try XCTUnwrap(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
  }

  private func changed(_ url: URL, to expected: Bool) async -> Bool {
    await waitUntil { CustomIcons.hasCustomIcon(url) == expected }
  }

  func testAChangedIconIsUndoneToThePreviousOneNotTheGeneric() async throws {
    let file = try harness.dir("Photos")
    let pane = await harness.pane()
    let item = try XCTUnwrap(pane.item(withID: file.path))
    XCTAssertTrue(pane.canChangeIcon(of: item))
    pane.changeIcon(of: item, toImageData: try pngData(1))
    let first = await changed(file, to: true)
    XCTAssertTrue(first, pane.alertMessage ?? "")
    let iconA = try CustomIcons.snapshot(file)
    // The icon lands before the operation finishes (undo, reload): a second
    // change while the first is still running is refused by the mutation gate.
    let idle = await waitUntil { !pane.isMutating }
    XCTAssertTrue(idle)
    pane.changeIcon(of: item, toImageData: try pngData(0))
    let second = await waitUntil { (try? CustomIcons.snapshot(file)) != iconA && !pane.isMutating }
    XCTAssertTrue(second, "changed, and the undo step registered")
    await harness.undo.undo()
    XCTAssertEqual(try CustomIcons.snapshot(file), iconA, "Undo brings icon A back")
    await harness.undo.undo()
    XCTAssertFalse(CustomIcons.hasCustomIcon(file), "and then no custom icon")
    await harness.undo.redo()
    XCTAssertEqual(try CustomIcons.snapshot(file), iconA)
  }

  func testAFolderIconIsSetAndRemovedWithOneUndoEach() async throws {
    let folder = try harness.dir("Projects")
    let pane = await harness.pane()
    let item = try XCTUnwrap(pane.item(withID: folder.path))
    pane.changeIcon(of: item, toImageData: try pngData(1))
    let set = await waitUntil { CustomIcons.hasCustomIcon(folder) && !pane.isMutating }
    XCTAssertTrue(set, pane.alertMessage ?? "")
    pane.removeCustomIcon(of: item)
    let removed = await waitUntil { !CustomIcons.hasCustomIcon(folder) && !pane.isMutating }
    XCTAssertTrue(removed)
    XCTAssertEqual(
      harness.undo.undoMenuTitle,
      String(localized: "Undo \(String(localized: "Remove Custom Icon"))"))
    await harness.undo.undo()
    XCTAssertTrue(CustomIcons.hasCustomIcon(folder))
  }

  func testTheIconChooserOffersPicturesButNotPDF() throws {
    XCTAssertFalse(CustomIconService.imageTypes.contains { $0.conforms(to: .pdf) })
    XCTAssertFalse(
      CustomIconService.imageTypes.contains { UTType.pdf.conforms(to: $0) },
      "no listed type admits a PDF either")
    XCTAssertTrue(CustomIconService.imageTypes.contains(.icns))
  }

  func testGarbageIsNotAnIconAndOnlyRealFoldersCanChange() async throws {
    let file = try harness.dir("Work")
    let plain = try harness.file("a.txt")
    let target = try harness.dir("Target")
    try FileManager.default.createSymbolicLink(
      at: harness.root.appendingPathComponent("Link"), withDestinationURL: target)
    let pane = await harness.pane()
    let item = try XCTUnwrap(pane.item(withID: file.path))
    pane.changeIcon(of: item, toImageData: Data("not a picture".utf8))
    let refused = await waitUntil { pane.alertMessage != nil }
    XCTAssertTrue(refused)
    XCTAssertFalse(CustomIcons.hasCustomIcon(file))
    let link = try XCTUnwrap(pane.items.first { $0.name == "Link" })
    XCTAssertFalse(pane.canChangeIcon(of: link), "a link shows its target's icon")
    XCTAssertFalse(
      pane.canChangeIcon(of: try XCTUnwrap(pane.item(withID: plain.path))),
      "folders only: a file's icon tells its type")
  }

  /// A change running in the pane dims the icon buttons in Properties; it
  /// does not take them away.
  func testAChangeInProgressDimsTheIconButtonsInsteadOfHidingThem() async throws {
    let folder = try harness.dir("Photos")
    let pane = await harness.pane()
    pane.selection = [folder.path]
    let registry = CommandRegistry()
    registry.registerIconCommands()
    pane.isMutating = true
    defer { pane.isMutating = false }
    XCTAssertTrue(pane.canChangeIcon(of: try XCTUnwrap(pane.item(withID: folder.path))))
    XCTAssertTrue(registry.isApplicable(.changeIcon, pane: pane))
    XCTAssertFalse(registry.isEnabled(.changeIcon, pane: pane))
  }

  /// A server that stopped answering would hold the system's icon lookup on
  /// the main thread for minutes: an item on a network volume is drawn by its
  /// kind and is never asked about itself, so its own icon does not show.
  func testANetworkItemGetsTheIconOfItsKindNotItsOwn() throws {
    let folder = try harness.dir("Shared")
    let picture = try XCTUnwrap(NSImage(data: try pngData(1)))
    XCTAssertTrue(NSWorkspace.shared.setIcon(picture, forFile: folder.path, options: []))
    let saved = IconProvider.isOnNetwork
    defer {
      IconProvider.isOnNetwork = saved
      IconProvider.forgetAll()
    }
    IconProvider.forgetAll()
    let own = IconProvider.icon(for: folder, isFolder: true)
    IconProvider.forgetAll()
    IconProvider.isOnNetwork = { $0.path.hasPrefix(folder.path) }
    let drawn = IconProvider.icon(for: folder, isFolder: true)
    XCTAssertEqual(
      drawn.tiffRepresentation, NSWorkspace.shared.icon(for: .folder).tiffRepresentation)
    XCTAssertNotEqual(drawn.tiffRepresentation, own.tiffRepresentation, "the own icon was set")
  }

  func testANetworkItemOfUnknownKindIsJudgedByItsName() {
    let saved = IconProvider.isOnNetwork
    defer { IconProvider.isOnNetwork = saved }
    IconProvider.isOnNetwork = { _ in true }
    let share = URL(fileURLWithPath: "/Volumes/NoSuchShare")
    let folder = IconProvider.icon(for: share.appendingPathComponent("Reports"))
    XCTAssertTrue(
      folder === IconProvider.icon(for: share.appendingPathComponent("A"), isFolder: true))
    let document = IconProvider.icon(for: share.appendingPathComponent("Plan.pdf"))
    XCTAssertTrue(document === IconProvider.icon(forExtension: "pdf"))
  }

  func testTheModesFollowTheRule() {
    XCTAssertFalse(IconProvider.usesTypeIcon(mode: .system, category: .code) { false })
    XCTAssertTrue(IconProvider.usesTypeIcon(mode: .byType, category: .wordProcessing) { true })
    XCTAssertTrue(
      IconProvider.usesTypeIcon(mode: .mixed, category: .code) { true }, "developer files always")
    XCTAssertFalse(
      IconProvider.usesTypeIcon(mode: .mixed, category: .wordProcessing) { true },
      "an app's document icon stays")
    XCTAssertTrue(
      IconProvider.usesTypeIcon(mode: .mixed, category: .spreadsheet) { false },
      "no app claims it: blank page replaced")
  }

  func testOneImagePerLookAndItDraws() throws {
    let python = FileTypeCatalog.info(fileExtension: "py", contentType: nil)
    let before = TypeIconRenderer.cachedCount
    let first = TypeIconRenderer.icon(for: python)
    XCTAssertTrue(first === TypeIconRenderer.icon(for: python), "cached per look, not per row")
    _ = TypeIconRenderer.icon(for: FileTypeCatalog.info(fileExtension: "log", contentType: nil))
    XCTAssertLessThanOrEqual(TypeIconRenderer.cachedCount, before + 2)
    let rep = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    first.draw(in: NSRect(x: 0, y: 0, width: 64, height: 64))
    NSGraphicsContext.restoreGraphicsState()
    let opaque = (0..<64).flatMap { x in (0..<64).map { y in (x, y) } }
      .filter { point in (rep.colorAt(x: point.0, y: point.1)?.alphaComponent ?? 0) > 0.5 }
    XCTAssertGreaterThan(opaque.count, 64 * 64 / 4, "a page is drawn, not an empty image")
  }

  func testALanguageLogoIsDrawnInsteadOfTheCodeGlyph() throws {
    TypeIconRenderer.assetBundle = Bundle(for: FileIconTests.self)
    defer { TypeIconRenderer.assetBundle = .main }
    func pixels(_ ext: String) throws -> Data {
      let rep = try XCTUnwrap(
        NSBitmapImageRep(
          bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8,
          samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
          colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
      TypeIconRenderer.icon(for: FileTypeCatalog.info(fileExtension: ext, contentType: nil))
        .draw(in: NSRect(x: 0, y: 0, width: 32, height: 32))
      NSGraphicsContext.restoreGraphicsState()
      return Data(bytes: try XCTUnwrap(rep.bitmapData), count: rep.bytesPerRow * 32)
    }
    // Same category, same colour band, same label length: only the glyph can differ.
    XCTAssertNotEqual(try pixels("py"), try pixels("rb"), "Python and Ruby show different logos")
  }

  func testEveryMappedLogoIsInTheAssetCatalog() {
    let bundle = Bundle(for: FileIconTests.self)
    let logos = Set(FileTypeCatalog.byExtension.values.compactMap(\.logo))
    XCTAssertGreaterThan(logos.count, 90)
    for logo in logos {
      XCTAssertNotNil(
        bundle.image(forResource: "lang-\(logo)"), "lang-\(logo) is missing from FileIcons.xcassets"
      )
    }
  }

  /// A small PNG may declare a huge canvas; the header decides before any decoding.
  func testAnIconIsRefusedByItsDeclaredPixelSize() throws {
    let small = try smallPNG()
    XCTAssertTrue(CustomIconService.fitsAnIcon(small))
    XCTAssertFalse(CustomIconService.fitsAnIcon(declaring(small, width: 60_000, height: 60_000)))
    XCTAssertFalse(
      CustomIconService.fitsAnIcon(
        declaring(small, width: 1, height: UInt32(CustomIconService.maxImageSide + 1))))
    XCTAssertFalse(CustomIconService.fitsAnIcon(Data("not a picture".utf8)))
  }

  /// A real 64×64 PNG.
  private func smallPNG() throws -> Data {
    let bitmap = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0))
    return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
  }

  /// The same file with its IHDR claiming another size (and a matching CRC):
  /// what a hostile file does to pass a bytes-only check.
  private func declaring(_ png: Data, width: UInt32, height: UInt32) -> Data {
    func be32(_ value: UInt32) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
    let signature = 8
    var ihdr = Data("IHDR".utf8) + be32(width) + be32(height)
    // depth, colour type, compression, filter, interlace: kept from the real file
    ihdr += png[(signature + 4 + 12)..<(signature + 4 + 17)]
    var patched = png.prefix(signature + 4)  // signature + chunk length
    patched += ihdr + be32(CRC32.checksum(ihdr))
    patched += png[(signature + 4 + 17 + 4)...]
    return patched
  }
}
