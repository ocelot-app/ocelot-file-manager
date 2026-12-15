import XCTest

final class SearchTests: XCTestCase {
  var sandbox: Sandbox!
  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  // MARK: Glob

  func testGlobTranslationTable() {
    let cases: [(glob: String, name: String, hit: Bool)] = [
      ("*.png", "photo.png", true), ("*.png", "photo.PNG", true), ("*.png", "photo.png.bak", false),
      ("report_?.txt", "report_1.txt", true), ("report_?.txt", "report_12.txt", false),
      ("a+b*", "a+b.c", true), ("a+b*", "aab", false), ("[x]", "[x]", true), ("[x]", "x", false),
    ]
    for c in cases {
      let m = SearchMatcher(query: SearchQuery(text: c.glob, matchMode: .glob))
      XCTAssertEqual(m.matchesName(c.name), c.hit, "glob \(c.glob) vs \(c.name)")
    }
    XCTAssertEqual(GlobTranslator.regex(from: "*.txt"), "^.*\\.txt$")
  }

  func testContainsAutoDetectsWildcards() {
    // "*.pdf" typed into the default (Contains) field must find PDFs.
    let star = SearchMatcher(query: SearchQuery(text: "*.pdf"))
    XCTAssertEqual(star.query.effectiveMatchMode, .glob)
    XCTAssertTrue(star.matchesName("Invoice 2026.PDF"))
    XCTAssertTrue(star.matchesName(".pdf"))
    XCTAssertFalse(star.matchesName("notes.pdf.bak"))
    let question = SearchMatcher(query: SearchQuery(text: "IMG_????.jpg"))
    XCTAssertTrue(question.matchesName("IMG_0042.jpg"))
    XCTAssertFalse(question.matchesName("IMG_42.jpg"))
    let everything = SearchMatcher(query: SearchQuery(text: "*"))
    XCTAssertTrue(everything.matchesName("anything at all"))
    let plain = SearchMatcher(query: SearchQuery(text: "pdf"))
    XCTAssertEqual(plain.query.effectiveMatchMode, .contains)
    XCTAssertTrue(plain.matchesName("report.pdf"))
    XCTAssertTrue(plain.matchesName("PDF scans"), "contains stays a substring match")
    let explicitRegex = SearchMatcher(query: SearchQuery(text: "a.*b", matchMode: .regex))
    XCTAssertEqual(
      explicitRegex.query.effectiveMatchMode, .regex, "explicit modes are never overridden")
    XCTAssertTrue(explicitRegex.matchesName("xaccby"))
  }

  func testUnicodeNormalizationAndDiacritics() {
    let nfd = "Caf" + "e\u{301}" + ".txt"  // as APFS/HFS+ store it
    let nfc = "Café.txt"
    XCTAssertNotEqual(Array(nfd.unicodeScalars), Array(nfc.unicodeScalars))
    for mode in [SearchMatchMode.contains, .glob, .regex] {
      let typed = SearchMatcher(
        query: SearchQuery(text: mode == .contains ? "café" : "caf*", matchMode: mode))
      XCTAssertTrue(typed.matchesName(nfd), "\(mode): NFC pattern must match NFD name")
      XCTAssertTrue(typed.matchesName(nfc), "\(mode): and the NFC name")
    }
    let glob = SearchMatcher(query: SearchQuery(text: "café.*", matchMode: .glob))
    XCTAssertTrue(glob.matchesName(nfd))
    let bare = SearchMatcher(query: SearchQuery(text: "cafe"))
    XCTAssertTrue(bare.matchesName(nfd), "contains ignores diacritics")
    XCTAssertTrue(bare.matchesName("CAFÉ menu"))
    let cyrillic = SearchMatcher(query: SearchQuery(text: "отчёт"))
    XCTAssertTrue(cyrillic.matchesName("Годовой ОТЧЁТ.docx"))
    XCTAssertTrue(cyrillic.matchesName("отчет.docx"), "ё and е differ only by a diacritic")
  }

  func testEmptyAndWhitespaceQueriesMatchEverything() {
    for text in ["", "   ", "\n"] {
      let m = SearchMatcher(query: SearchQuery(text: text))
      XCTAssertTrue(m.matchesName("x"), "'\(text)' must not filter")
      XCTAssertTrue(SearchQuery(text: text).isEmpty)
    }
    let padded = SearchMatcher(query: SearchQuery(text: "  *.pdf  "))
    XCTAssertTrue(padded.matchesName("a.pdf"))
  }

  func testDeepWalkFindsExtensionsInNestedFolders() throws {
    try sandbox.file("Invoice.PDF")
    let nested = try sandbox.dir("2026/Q3")
    try sandbox.file("scan.pdf", in: nested)
    try sandbox.file("notes.pdf.bak", in: nested)
    try sandbox.file("pdf-list.txt")
    try sandbox.dir("Old PDFs")
    var found: [String] = []
    try SearchEngine.walk(
      query: SearchQuery(text: "*.pdf"), root: sandbox.root, includeHidden: false, batchSize: 10
    ) {
      found += $0.map(\.name)
    }
    XCTAssertEqual(Set(found), ["Invoice.PDF", "scan.pdf"])
    var shallow: [String] = []
    try SearchEngine.walk(
      query: SearchQuery(text: "*.pdf", deep: false), root: sandbox.root, includeHidden: false,
      batchSize: 10
    ) { shallow += $0.map(\.name) }
    XCTAssertEqual(shallow, ["Invoice.PDF"], "shallow search stays in the root folder")
    var contains: [String] = []
    try SearchEngine.walk(
      query: SearchQuery(text: "pdf"), root: sandbox.root, includeHidden: false, batchSize: 10
    ) {
      contains += $0.map(\.name)
    }
    XCTAssertEqual(
      Set(contains), ["Invoice.PDF", "scan.pdf", "notes.pdf.bak", "pdf-list.txt", "Old PDFs"])
  }

  // MARK: Spotlight (contents)

  func testSpotlightPredicateAndPostFilter() throws {
    let plain = SpotlightSearch.predicate(for: SearchQuery(text: "invoice total", field: .contents))
    XCTAssertEqual(plain.predicateFormat, "kMDItemTextContent CONTAINS[cd] \"invoice total\"")
    let wild = SpotlightSearch.predicate(for: SearchQuery(text: "inv*ce", field: .contents))
    XCTAssertEqual(wild.predicateFormat, "kMDItemTextContent LIKE[cd] \"inv*ce\"")

    let root = sandbox.root
    let top = makeItem(
      "a.txt", type: "public.plain-text", url: root.appendingPathComponent("a.txt"))
    let nested = makeItem(
      "b.txt", type: "public.plain-text", url: root.appendingPathComponent("sub/b.txt"))
    let outside = makeItem(
      "c.txt", type: "public.plain-text",
      url: root.deletingLastPathComponent().appendingPathComponent("c.txt"))
    let sibling = makeItem(
      "d.txt", type: "public.plain-text",
      url: URL(fileURLWithPath: root.path + "-other/d.txt"))
    let hidden = makeItem(
      ".secret.txt", isHidden: true, type: "public.plain-text",
      url: root.appendingPathComponent(".secret.txt"))
    let deep = SearchQuery(text: "whatever", field: .contents, deep: true)
    let shallow = SearchQuery(text: "whatever", field: .contents, deep: false)
    XCTAssertTrue(SpotlightSearch.accepts(top, root: root, query: deep, includeHidden: false))
    XCTAssertTrue(SpotlightSearch.accepts(nested, root: root, query: deep, includeHidden: false))
    XCTAssertFalse(
      SpotlightSearch.accepts(nested, root: root, query: shallow, includeHidden: false),
      "This Folder excludes subfolders")
    XCTAssertFalse(SpotlightSearch.accepts(outside, root: root, query: deep, includeHidden: false))
    XCTAssertFalse(
      SpotlightSearch.accepts(sibling, root: root, query: deep, includeHidden: false),
      "prefix match is per path component")
    XCTAssertTrue(
      SpotlightSearch.accepts(
        sibling, root: URL(fileURLWithPath: "/"), query: deep, includeHidden: false),
      "'/' contains everything")
    XCTAssertFalse(SpotlightSearch.accepts(hidden, root: root, query: deep, includeHidden: false))
    XCTAssertTrue(SpotlightSearch.accepts(hidden, root: root, query: deep, includeHidden: true))
    // Text is ignored by the post-filter (Spotlight matched the contents); other filters still apply.
    let images = SearchQuery(text: "whatever", field: .contents, kind: .images)
    XCTAssertFalse(SpotlightSearch.accepts(top, root: root, query: images, includeHidden: false))
    let docs = SearchQuery(text: "whatever", field: .contents, kind: .documents)
    XCTAssertTrue(SpotlightSearch.accepts(top, root: root, query: docs, includeHidden: false))
  }

  func testPrefixParsingAndPlan() {
    func parsed(_ text: String, _ field: SearchField = .name) -> SearchParsedText {
      SearchQuery(text: text, field: field).parsed
    }
    XCTAssertEqual(SearchQuery(text: "*.pdf").plan, .name)
    XCTAssertEqual(SearchQuery(text: "invoice", field: .contents).plan, .contents)
    XCTAssertEqual(SearchQuery(text: "invoice", field: .everything).plan, .both(intersect: false))
    let p = parsed("invoice", .everything)
    XCTAssertEqual(p.name, "invoice")
    XCTAssertEqual(p.content, "invoice")
    XCTAssertFalse(p.explicitName)
    XCTAssertFalse(p.explicitContent)

    let both = SearchQuery(text: "name:*.pdf content:invoice")
    XCTAssertEqual(both.plan, .both(intersect: true))
    XCTAssertEqual(both.namePattern, "*.pdf")
    XCTAssertEqual(both.contentText, "invoice")
    XCTAssertEqual(both.effectiveMatchMode, .glob, "wildcards in the name part still auto-glob")

    let quoted = SearchQuery(text: "contents:\"invoice total\" name:report", field: .contents)
    XCTAssertEqual(quoted.contentText, "invoice total")
    XCTAssertEqual(quoted.namePattern, "report")
    XCTAssertEqual(quoted.plan, .both(intersect: true))

    let onlyContent = SearchQuery(text: "content:invoice")
    XCTAssertEqual(onlyContent.plan, .contents, "a content prefix overrides the Name field")
    XCTAssertEqual(onlyContent.namePattern, "")
    let onlyName = SearchQuery(text: "NAME:report", field: .contents)
    XCTAssertEqual(
      onlyName.plan, .name, "prefixes are case-insensitive and override the Contents field")
    let mixed = SearchQuery(text: "draft name:report", field: .contents)
    XCTAssertEqual(
      mixed.plan, .both(intersect: true),
      "free text follows the field, the prefix pins the other side")
    XCTAssertEqual(mixed.contentText, "draft")
    XCTAssertEqual(mixed.namePattern, "report")
    XCTAssertEqual(SearchParsedText.tokens(of: "a \"b c\"  d"), ["a", "b c", "d"])
    XCTAssertEqual(SearchQuery(text: "name:").plan, .name, "an empty prefix is harmless")
  }

  func testSpotlightIntersectionAppliesNamePattern() {
    let root = sandbox.root
    let pdf = makeItem(
      "report.pdf", type: "com.adobe.pdf", url: root.appendingPathComponent("report.pdf"))
    let txt = makeItem(
      "report.txt", type: "public.plain-text", url: root.appendingPathComponent("report.txt"))
    let intersect = SearchQuery(text: "name:*.pdf content:invoice")
    XCTAssertEqual(SpotlightSearch.source(for: intersect), .both)
    XCTAssertTrue(SpotlightSearch.accepts(pdf, root: root, query: intersect, includeHidden: false))
    XCTAssertFalse(SpotlightSearch.accepts(txt, root: root, query: intersect, includeHidden: false))
    let union = SearchQuery(text: "invoice", field: .everything)
    XCTAssertEqual(SpotlightSearch.source(for: union), .contents)
    XCTAssertTrue(
      SpotlightSearch.accepts(txt, root: root, query: union, includeHidden: false),
      "union: Spotlight hits are not name-filtered")
    XCTAssertEqual(
      SpotlightSearch.predicate(for: intersect).predicateFormat,
      "kMDItemTextContent CONTAINS[cd] \"invoice\"")
  }

  func testEverythingDeliversTheNameHitsAndEndsWhenSpotlightFindsNothing() async throws {
    // Spotlight does not index the sandbox, so the merged stream must still
    // deliver the name hits and finish (Spotlight degrades silently).
    try sandbox.file("invoice.txt")
    try sandbox.file("other.txt")
    var hits: [(String, SearchMatchSource)] = []
    for try await event in SearchEngine().results(
      for: SearchQuery(text: "invoice", field: .everything),
      in: sandbox.root, includeHidden: false, batchSize: 10)
    {
      if case .matches(let batch, let source) = event { hits += batch.map { ($0.name, source) } }
    }
    XCTAssertEqual(hits.map(\.0), ["invoice.txt"])
    XCTAssertEqual(hits.map(\.1), [.name])
  }

  func testSearchQueryFieldRoundTripsAndDefaultsToName() throws {
    XCTAssertEqual(SearchQuery().field, .name)
    let q = SearchQuery(text: "x", field: .contents)
    let data = try JSONEncoder().encode(q)
    XCTAssertEqual(try JSONDecoder().decode(SearchQuery.self, from: data), q)
  }

  func testRegexAndInvalidRegexFallsBackToContains() {
    let re = SearchMatcher(query: SearchQuery(text: "report_\\d+", matchMode: .regex))
    XCTAssertTrue(re.matchesName("Report_42.pdf"))
    XCTAssertFalse(re.matchesName("report_x.pdf"))
    let bad = SearchMatcher(query: SearchQuery(text: "a(b", matchMode: .regex))
    XCTAssertTrue(bad.usesLiteralFallback)
    XCTAssertTrue(bad.matchesName("xa(by"))
    XCTAssertFalse(bad.matchesName("ab"))
  }

  // MARK: Predicates

  /// A pattern that backtracks exponentially gives up within its time limit
  /// instead of holding the search on one name.
  func testACatastrophicRegexGivesUpOnTime() {
    let matcher = SearchMatcher(query: SearchQuery(text: "(a*)*b", matchMode: .regex))
    let clock = ContinuousClock()
    let elapsed = clock.measure {
      XCTAssertFalse(matcher.matchesName(String(repeating: "a", count: 255)))
    }
    XCTAssertLessThan(elapsed, .seconds(2), "40 s and more without the limit")
    XCTAssertTrue(matcher.matchesName("aaab"), "a pattern that matches still does")
  }

  func testKindPredicates() {
    let folder = makeItem("Docs", isDirectory: true, type: "public.folder")
    let app = makeItem(
      "Tool.app", isDirectory: true, isPackage: true, type: "com.apple.application-bundle")
    let txt = makeItem("a.txt", type: "public.plain-text")
    let png = makeItem("a.png", type: "public.png")
    let mov = makeItem("a.mov", type: "com.apple.quicktime-movie")
    let mp3 = makeItem("a.mp3", type: "public.mp3")
    let zip = makeItem("a.zip", type: "public.zip-archive")
    func kinds(_ item: FileItem) -> Set<SearchKind> {
      Set(
        SearchKind.allCases.filter { SearchMatcher(query: SearchQuery(kind: $0)).matchesKind(item) }
      )
    }
    XCTAssertEqual(kinds(folder), [.any, .folders])
    XCTAssertEqual(kinds(app), [.any], "a package is neither a folder nor a document")
    XCTAssertEqual(kinds(txt), [.any, .documents])
    XCTAssertEqual(kinds(png), [.any, .images])
    XCTAssertEqual(kinds(mov), [.any, .videos])
    XCTAssertEqual(kinds(mp3), [.any, .audio])
    XCTAssertEqual(kinds(zip), [.any, .archives])
  }

  func testDateAndSizePredicates() {
    let cal = Calendar(identifier: .gregorian)
    var comps = DateComponents()
    comps.year = 2026
    comps.month = 10
    comps.day = 15
    comps.hour = 12
    let now = cal.date(from: comps)!
    let day = 86_400.0
    func item(_ age: TimeInterval, size: Int64? = 10) -> FileItem {
      makeItem("f", size: size, modified: now.addingTimeInterval(-age))
    }
    func matches(_ date: SearchDate, _ it: FileItem) -> Bool {
      SearchMatcher(query: SearchQuery(date: date), now: now, calendar: cal).matchesDate(it)
    }
    XCTAssertTrue(matches(.today, item(3_600)))
    XCTAssertFalse(matches(.today, item(2 * day)))
    XCTAssertTrue(matches(.thisMonth, item(10 * day)))
    XCTAssertFalse(matches(.thisMonth, item(20 * day)))
    XCTAssertTrue(matches(.thisYear, item(200 * day)))
    XCTAssertFalse(matches(.thisYear, item(300 * day)))
    XCTAssertTrue(matches(.olderThanYear, item(400 * day)))
    XCTAssertFalse(matches(.olderThanYear, item(100 * day)))
    XCTAssertFalse(matches(.today, makeItem("nodate")))

    func sized(_ s: SearchSize, _ bytes: Int64) -> Bool {
      SearchMatcher(query: SearchQuery(size: s)).matchesSize(makeItem("f", size: bytes))
    }
    XCTAssertTrue(sized(.under1MB, 999_999))
    XCTAssertTrue(sized(.from1To10MB, 1_000_000))
    XCTAssertTrue(sized(.from10To100MB, 50_000_000))
    XCTAssertTrue(sized(.from100MBTo1GB, 999_999_999))
    XCTAssertTrue(sized(.over1GB, 1_000_000_000))
    XCTAssertFalse(sized(.under1MB, 1_000_000))
    XCTAssertFalse(
      SearchMatcher(query: SearchQuery(size: .under1MB)).matchesSize(
        makeItem("d", isDirectory: true)))
  }

  func testSearchResourceKeysOmitTags() {
    XCTAssertFalse(DirectoryLoader.searchResourceKeys.contains(.tagNamesKey))
    XCTAssertTrue(DirectoryLoader.resourceKeys.contains(.tagNamesKey))
  }

  // MARK: Fixture tree

  /// 30 files: 10 .txt at top, 10 .png in Pics/, 5 .txt in Pics/Deep/, 3 inside Sample.app,
  /// 2 in a hidden folder; plus a symlinked folder that would double everything if followed.
  private func buildTree() throws {
    for i in 0..<10 { try sandbox.file("note\(i).txt", bytes: 10) }
    let pics = try sandbox.dir("Pics")
    for i in 0..<10 { try sandbox.file("img\(i).png", bytes: 2_000_000, in: pics) }
    let deep = try sandbox.dir("Deep", in: pics)
    for i in 0..<5 { try sandbox.file("deep\(i).txt", bytes: 10, in: deep) }
    let app = try sandbox.dir("Sample.app")
    for i in 0..<3 { try sandbox.file("inner\(i).txt", bytes: 10, in: app) }
    let hidden = try sandbox.dir(".secret")
    for i in 0..<2 { try sandbox.file("hidden\(i).txt", bytes: 10, in: hidden) }
    try FileManager.default.createSymbolicLink(
      at: sandbox.root.appendingPathComponent("PicsLink"),
      withDestinationURL: pics)
  }

  private func collect(_ query: SearchQuery, includeHidden: Bool = false) async throws -> [String] {
    var names: [String] = []
    for try await event in SearchEngine().results(
      for: query, in: sandbox.root, includeHidden: includeHidden, batchSize: 7)
    {
      if case .matches(let batch, _) = event { names += batch.map(\.name) }
    }
    return names.sorted()
  }

  func testDeepSearchSkipsPackagesSymlinksAndHidden() async throws {
    try buildTree()
    let txt = try await collect(SearchQuery(text: "*.txt", matchMode: .glob, deep: true))
    XCTAssertEqual(
      txt.count, 15,
      "10 top + 5 deep; not Sample.app internals, not hidden, not via symlink: \(txt)")
    XCTAssertFalse(txt.contains("inner0.txt"))
    XCTAssertFalse(txt.contains("hidden0.txt"))

    let withHidden = try await collect(
      SearchQuery(text: "*.txt", matchMode: .glob, deep: true), includeHidden: true)
    XCTAssertEqual(withHidden.count, 17)

    let shallow = try await collect(SearchQuery(text: "*.txt", matchMode: .glob, deep: false))
    XCTAssertEqual(shallow.count, 10)

    let images = try await collect(
      SearchQuery(text: "", deep: true, kind: .images, size: .from1To10MB))
    XCTAssertEqual(images.count, 10, "png via UTType + size bucket")

    let folders = try await collect(SearchQuery(text: "", deep: true, kind: .folders))
    XCTAssertEqual(
      folders, ["Deep", "Pics"], "symlink and package are not folders; hidden skipped")

    let docs = try await collect(SearchQuery(text: "", deep: true, kind: .documents))
    XCTAssertEqual(docs.count, 15, "documents exclude directories and images")

    let app = try await collect(SearchQuery(text: "Sample", deep: true))
    XCTAssertEqual(app, ["Sample.app"], "the package itself is a result, its contents are not")
  }

  func testStreamBatchesAndCancellation() async throws {
    try buildTree()
    var batches = 0
    for try await event in SearchEngine().results(
      for: SearchQuery(text: "", deep: true), in: sandbox.root,
      includeHidden: false, batchSize: 7)
    {
      guard case .matches(let batch, _) = event else { continue }
      XCTAssertLessThanOrEqual(batch.count, 7)
      batches += 1
      if batches == 2 { break }  // consumer stops early → walk is cancelled, no hang
    }
    XCTAssertEqual(batches, 2)
  }

  func testBreadthFirstShowsNearbyHitsFirstAndFlushesSparseMatches() throws {
    // Hits near the top of a huge tree show at once: a depth-first walk that
    // buffers a batch before emitting would show "0 results" for a long time.
    let deep = try sandbox.dir("a/b/c/d")
    for i in 0..<300 { try sandbox.file("filler\(i).txt", in: deep) }
    try sandbox.file("deep.pdf", in: deep)
    for i in 0..<120 { try sandbox.file("noise\(i).txt") }
    try sandbox.file("top.pdf")
    var batches: [[String]] = []
    var progressReports = 0
    try SearchEngine.walk(
      query: SearchQuery(text: "*.pdf"), root: sandbox.root, includeHidden: false,
      batchSize: 1_000, emit: { batches.append($0.map(\.name)) },
      progress: { _ in progressReports += 1 })
    XCTAssertEqual(batches.flatMap { $0 }.sorted(), ["deep.pdf", "top.pdf"])
    XCTAssertEqual(
      batches.first?.first, "top.pdf", "the searched folder's own hit comes before deep ones")
    XCTAssertGreaterThanOrEqual(progressReports, 1, "the final scanned count is always reported")
    var unreadableRoot = false
    do {
      try SearchEngine.walk(
        query: SearchQuery(text: "x"), root: sandbox.root.appendingPathComponent("missing"),
        includeHidden: false, batchSize: 10, emit: { _ in })
    } catch { unreadableRoot = true }
    XCTAssertTrue(unreadableRoot, "an unlistable root is an error, not an empty result")
  }

  func testSearchTagsFilter() {
    let tagged = FileItem(
      url: URL(fileURLWithPath: "/x/a.txt"), isDirectory: false, tagNames: ["Green", "Work"])
    let plain = FileItem(url: URL(fileURLWithPath: "/x/b.txt"), isDirectory: false)
    let m = SearchMatcher(query: SearchQuery(tags: ["Green"]))
    XCTAssertTrue(m.matchesTags(tagged))
    XCTAssertFalse(m.matchesTags(plain))
    XCTAssertTrue(SearchMatcher(query: SearchQuery()).matchesTags(plain))
  }

  func testADeepSearchNeverEntersAnotherVolume() {
    let folder = FileItem(url: URL(fileURLWithPath: "/x/f"), name: "f", isDirectory: true)
    XCTAssertTrue(SearchEngine.descends(into: folder, isVolume: false))
    XCTAssertFalse(SearchEngine.descends(into: folder, isVolume: true), "a mount point")
  }
}
