import XCTest

final class SortSpecTests: XCTestCase {
  func testNaturalNameSort() {
    let items = [makeItem("file10.txt"), makeItem("file2.txt"), makeItem("File1.txt")]
    let names = SortSpec(field: .name, ascending: true, dirsFirst: false).sorted(items).map(\.name)
    XCTAssertEqual(names, ["File1.txt", "file2.txt", "file10.txt"])
  }

  func testDescendingReversesPrimaryKey() {
    let items = [makeItem("b"), makeItem("a"), makeItem("c")]
    let names = SortSpec(field: .name, ascending: false, dirsFirst: false).sorted(items).map(\.name)
    XCTAssertEqual(names, ["c", "b", "a"])
  }

  func testDirsFirstPartitionTreatsPackagesAsFiles() {
    let items = [
      makeItem("zeta.txt"), makeItem("Alpha", isDirectory: true),
      makeItem("App.app", isDirectory: true, isPackage: true), makeItem("beta", isDirectory: true),
    ]
    let names = SortSpec(field: .name, ascending: true, dirsFirst: true).sorted(items).map(\.name)
    XCTAssertEqual(names, ["Alpha", "beta", "App.app", "zeta.txt"])
  }

  func testSizeSortDirsCountAsMinusOneAndTiebreakByName() {
    let items = [
      makeItem("big", size: 300), makeItem("small", size: 10),
      makeItem("dir", isDirectory: true), makeItem("also-small", size: 10),
    ]
    let asc = SortSpec(field: .size, ascending: true, dirsFirst: false).sorted(items).map(\.name)
    XCTAssertEqual(asc, ["dir", "also-small", "small", "big"])
    let desc = SortSpec(field: .size, ascending: false, dirsFirst: false).sorted(items).map(\.name)
    XCTAssertEqual(
      desc, ["big", "also-small", "small", "dir"], "tiebreak stays by name even when descending")
  }

  func testDateAndKindSort() {
    let old = Date(timeIntervalSince1970: 1_000)
    let new = Date(timeIntervalSince1970: 2_000)
    let items = [
      makeItem("n", modified: new, kind: "Zip archive"),
      makeItem("o", modified: old, kind: "Folder"),
      makeItem("u", modified: nil, kind: "Document"),
    ]
    XCTAssertEqual(
      SortSpec(field: .dateModified, ascending: true, dirsFirst: false)
        .sorted(items).map(\.name), ["u", "o", "n"])
    XCTAssertEqual(
      SortSpec(field: .kind, ascending: true, dirsFirst: false)
        .sorted(items).map(\.name), ["u", "o", "n"])
  }

  func testTagSortGroupsByTextTagsAndIgnoresColours() {
    let items = [
      makeItem("plain"), makeItem("work").withTags(["Work"]),
      makeItem("red-only").withTags(["Red"]),
      makeItem("mixed").withTags(["Red", "Archive"]), makeItem("also-work").withTags(["Work"]),
    ]
    let ascending = SortSpec(field: .tags, ascending: true, dirsFirst: false).sorted(items).map(
      \.name)
    XCTAssertEqual(
      ascending, ["mixed", "also-work", "work", "plain", "red-only"],
      "text tags first; a colour-only item sorts with the untagged, as its cell is empty")
    let descending = SortSpec(field: .tags, ascending: false, dirsFirst: false).sorted(items).map(
      \.name)
    XCTAssertEqual(descending, ["plain", "red-only", "also-work", "work", "mixed"])
    XCTAssertEqual(SortSpec.tagsText(["Archive", "Work"]), "Archive, Work")
    XCTAssertEqual(SortSpec.tagsText([]), "")
  }

  func testCreatedAddedAccessedAndOwnerSortUnreadValuesFirst() {
    func item(_ name: String, day: Double?, owner: String?) -> FileItem {
      let date = day.map { Date(timeIntervalSince1970: $0 * 86_400) }
      return FileItem(
        url: URL(fileURLWithPath: "/sandbox/\(name)"), isDirectory: false,
        details: ItemDetails(owner: owner, added: date, accessed: date), created: date)
    }
    let items = [
      item("new", day: 3, owner: "zoe"), item("unread", day: nil, owner: nil),
      item("old", day: 1, owner: "adam"),
    ]
    for field in [SortField.dateCreated, .dateAdded, .dateAccessed] {
      XCTAssertEqual(
        SortSpec(field: field, ascending: true, dirsFirst: false).sorted(items).map(\.name),
        ["unread", "old", "new"], "\(field)")
    }
    XCTAssertEqual(
      SortSpec(field: .owner, ascending: true, dirsFirst: false).sorted(items).map(\.name),
      ["unread", "old", "new"])
  }

  func testFoldersJoinASizeSortOnlyWhenTheirSizeIsKnown() {
    let items = [
      makeItem("big", isDirectory: true), makeItem("tiny", isDirectory: true),
      makeItem("mid.txt", size: 50), makeItem("unknown", isDirectory: true),
    ]
    let sizes: [FileItem.ID: Int64] = [items[0].id: 1_000, items[1].id: 1]
    let ascending = SortSpec(field: .size, ascending: true, dirsFirst: false).sorted(
      items, folderSizes: sizes)
    XCTAssertEqual(
      ascending.map(\.name), ["unknown", "tiny", "mid.txt", "big"],
      "unmeasured folders sort below every size")
    let plain = SortSpec(field: .size, ascending: true, dirsFirst: false).sorted(items)
    XCTAssertEqual(
      plain.map(\.name), ["big", "tiny", "unknown", "mid.txt"],
      "without sizes folders tie and keep name order")
  }
}
