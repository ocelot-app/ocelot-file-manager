import XCTest

/// File-type icons: which category, label and logo a file gets.
final class FileTypeCatalogTests: XCTestCase {
  private func info(_ ext: String, _ type: String? = nil) -> FileTypeInfo {
    FileTypeCatalog.info(fileExtension: ext, contentType: type)
  }

  func testTheSystemTypeDecidesAndTheTableOnlyFillsIn() {
    XCTAssertEqual(
      info("ts", "public.mpeg-2-transport-stream").category, .video,
      "a real transport stream stays a video")
    XCTAssertNil(
      info("ts", "public.mpeg-2-transport-stream").logo, "and never wears TypeScript's logo")
    XCTAssertEqual(
      info("mts", "public.avchd-mpeg-2-transport-stream").category, .video, "a camera's AVCHD clip")
    XCTAssertNil(info("mts", "public.avchd-mpeg-2-transport-stream").logo)
    let typescript = info("ts", "public.source-code")  // what the listing reports after sniffing
    XCTAssertEqual(typescript.category, .code)
    XCTAssertEqual(typescript.logo, "lang-typescript")
    XCTAssertEqual(info("PY", "public.python-script").logo, "lang-python", "extensions in any case")
    XCTAssertEqual(
      info("md", "net.daringfireball.markdown").category, .markdown,
      "the system says only text: the table refines")
    XCTAssertEqual(info("json", "public.json").logo, "lang-json")
    XCTAssertEqual(info("rs").category, .code, "unknown to the system: the table decides")
    XCTAssertEqual(info("rs").logo, "lang-rust")
    XCTAssertEqual(info("log", "com.apple.log").category, .log)
    XCTAssertNil(info("log").logo)
  }

  func testSwiftGetsTheCodeGlyphNeverAMark() {
    let swift = info("swift", "public.swift-source")
    XCTAssertEqual(swift.category, .code)
    XCTAssertEqual(FileTypeCatalog.resolvedCategory(system: .video, table: .code), .video)
    XCTAssertEqual(
      FileTypeCatalog.resolvedCategory(system: .plainText, table: .markdown), .markdown)
    XCTAssertEqual(FileTypeCatalog.resolvedCategory(system: nil, table: .code), .code)
    XCTAssertNil(swift.logo)
  }

  func testADeniedLogoLeavesTheCategoryGlyph() {
    let rust = FileTypeCatalog.info(fileExtension: "rs", contentType: nil, denied: ["rust"])
    XCTAssertEqual(rust.category, .code, "the file keeps its category")
    XCTAssertNil(rust.logo, "and wears no logo")
    XCTAssertEqual(info("rs").logo, "lang-rust", "nothing is denied by default")
    let shipped = Set(FileTypeCatalog.byExtension.values.compactMap(\.logo))
    XCTAssertTrue(
      FileTypeCatalog.deniedLogos.isSubset(of: shipped),
      "a denied name that matches no shipped logo would switch nothing off")
  }

  func testTheContentTypeDecidesForEverythingElse() {
    XCTAssertEqual(info("mp4", "public.mpeg-4").category, .video)
    XCTAssertEqual(info("png", "public.png").category, .image)
    XCTAssertEqual(
      info("pyx", "public.python-script").category, .code, "conformance: a Python script is code")
    XCTAssertEqual(
      info("key", "com.apple.iwork.keynote.key").category, .presentation, ".key is left to the type"
    )
    XCTAssertEqual(info("zzqq").category, .unknown)
    XCTAssertEqual(info("").category, .unknown)
  }

  func testLabelsAreCappedAndEveryLogoIsAnAssetName() {
    XCTAssertEqual(info("markdown").label, "MARKD")
    XCTAssertEqual(info("swift").label, "SWIFT")
    XCTAssertEqual(info("").label, "")
    XCTAssertLessThanOrEqual(
      FileTypeCatalog.byExtension.keys.map { info($0).label.count }.max() ?? 0,
      FileTypeCatalog.maxLabelLength)
    for (ext, entry) in FileTypeCatalog.byExtension {
      if let logo = entry.logo { XCTAssertFalse(logo.contains("/"), "\(ext): a bare asset name") }
    }
    XCTAssertNil(FileTypeCatalog.byExtension["swift"], "Swift is never mapped to drawn art")
  }

  func testMixedModeReplacesDeveloperFilesOnly() {
    XCTAssertTrue(FileTypeCategory.code.replacedInMixed)
    XCTAssertTrue(FileTypeCategory.data.replacedInMixed)
    XCTAssertTrue(FileTypeCategory.unknown.replacedInMixed)
    XCTAssertFalse(
      FileTypeCategory.wordProcessing.replacedInMixed, "documents keep their app's icon")
    XCTAssertFalse(FileTypeCategory.image.replacedInMixed)
    XCTAssertFalse(FileTypeCategory.pdf.replacedInMixed)
  }
}
