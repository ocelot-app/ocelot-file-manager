import AppKit
import SwiftUI
import XCTest

/// The conflict sheet, one clash at a time.
@MainActor
final class ConflictWalkthroughTests: XCTestCase {
  private func conflict(
    _ name: String, folders: Bool = false,
    existing: (size: Int64?, day: Double?) = (100, 1),
    incoming: (size: Int64?, day: Double?) = (100, 1)
  ) -> Conflict {
    func date(_ day: Double?) -> Date? { day.map { Date(timeIntervalSince1970: $0 * 86_400) } }
    return Conflict(
      source: URL(fileURLWithPath: "/src/\(name)"),
      destination: URL(fileURLWithPath: "/dst/\(name)"),
      incomingIsDirectory: folders, existingIsDirectory: folders, sameVolume: true,
      existingSize: existing.size, existingModified: date(existing.day),
      incomingSize: incoming.size, incomingModified: date(incoming.day))
  }

  func testEachClashIsAnsweredInTurnAndTheLastAnswerFinishes() {
    let a = conflict("a.txt")
    let b = conflict("b.txt")
    let walk = ConflictWalkthrough(conflicts: [a, b])
    XCTAssertEqual(walk.current, a)
    XCTAssertEqual(walk.remaining, 1)
    walk.choose(.replace)
    XCTAssertEqual(walk.current, b)
    XCTAssertFalse(walk.isFinished)
    walk.choose(.skip)
    XCTAssertTrue(walk.isFinished)
    XCTAssertEqual(walk.resolutions, [a.id: .replace, b.id: .skip])
  }

  func testDoTheSameForTheRestAnswersEveryRemainingClash() {
    let files = [conflict("a"), conflict("b"), conflict("c")]
    let walk = ConflictWalkthrough(conflicts: files)
    walk.choose(.skip)
    walk.applyToRest = true
    walk.choose(.replace)
    XCTAssertTrue(walk.isFinished)
    XCTAssertEqual(
      walk.resolutions, [files[0].id: .skip, files[1].id: .replace, files[2].id: .replace])
  }

  /// A/B/B into A: the B already there holds the one arriving, so Replace is
  /// not offered, and "the same for the rest" with Replace keeps both there.
  func testAnItemHoldingTheArrivingOneCannotBeReplaced() {
    var parent = conflict("B", folders: true)
    parent.existingHoldsSource = true
    let other = conflict("C", folders: true)
    XCTAssertEqual(ConflictWalkthrough.choices(for: parent), [.skip, .keepBoth, .merge])
    XCTAssertEqual(ConflictWalkthrough.defaultChoice(for: parent), .merge)
    let walk = ConflictWalkthrough(conflicts: [other, parent])
    walk.applyToRest = true
    walk.choose(.replace)
    XCTAssertEqual(walk.resolutions, [other.id: .replace, parent.id: .keepBoth])
  }

  func testMergeAppliesToFolderPairsOnlyAndReturnNeverDestroys() {
    let folder = conflict("Photos", folders: true)
    let file = conflict("a.txt")
    XCTAssertEqual(ConflictWalkthrough.choices(for: folder), [.skip, .replace, .keepBoth, .merge])
    XCTAssertEqual(ConflictWalkthrough.choices(for: file), [.skip, .replace, .keepBoth])
    XCTAssertEqual(ConflictWalkthrough.defaultChoice(for: folder), .merge)
    XCTAssertEqual(
      ConflictWalkthrough.defaultChoice(for: file), .keepBoth, "Return keeps both, never replaces")
    let walk = ConflictWalkthrough(conflicts: [folder, file])
    walk.applyToRest = true
    walk.choose(.merge)
    XCTAssertEqual(
      walk.resolutions, [folder.id: .merge, file.id: .keepBoth],
      "a file cannot merge: it keeps both")
  }

  func testNewerAndLargerAreMarkedOnTheRightSideWithinTheTimeTolerance() {
    let newerIncoming = conflict("a", existing: (100, 1), incoming: (300, 3))
    XCTAssertEqual(
      ConflictWalkthrough.comparison(newerIncoming), .init(newer: .incoming, larger: .incoming))
    let olderSmallerIncoming = conflict("b", existing: (300, 3), incoming: (100, 1))
    XCTAssertEqual(
      ConflictWalkthrough.comparison(olderSmallerIncoming),
      .init(newer: .existing, larger: .existing))
    var sameMoment = conflict("c", existing: (100, nil), incoming: (100, nil))
    XCTAssertEqual(
      ConflictWalkthrough.comparison(sameMoment), .init(), "unknown dates, equal sizes: no badge")
    sameMoment = Conflict(
      source: sameMoment.source, destination: sameMoment.destination,
      incomingIsDirectory: false, existingIsDirectory: false, sameVolume: true, existingSize: 1,
      existingModified: Date(timeIntervalSince1970: 1_000),
      incomingSize: 1, incomingModified: Date(timeIntervalSince1970: 1_001.5))
    XCTAssertNil(ConflictWalkthrough.comparison(sameMoment).newer, "FAT and SMB round times to 2 s")
    XCTAssertNil(
      ConflictWalkthrough.comparison(
        conflict("D", folders: true, existing: (nil, 1), incoming: (nil, 1))
      ).larger)
  }

  func testTheSheetSaysWhereTheReplacedItemGoesOnlyWhenItGoesToTheTrash() {
    let file = conflict("a.txt")
    var holdsSource = conflict("D", folders: true)
    holdsSource.existingHoldsSource = true
    var plan = OperationPlan(
      kind: .copy, destination: URL(fileURLWithPath: "/dst"), steps: [],
      conflicts: [file, holdsSource], rejected: [], totalItems: 2)
    XCTAssertTrue(ConflictWalkthrough.saysReplacedGoToTrash(file, in: plan))
    XCTAssertFalse(
      ConflictWalkthrough.saysReplacedGoToTrash(holdsSource, in: plan), "Replace is not offered")
    plan.replacedGoToTrash = false
    XCTAssertFalse(ConflictWalkthrough.saysReplacedGoToTrash(file, in: plan))
  }

  /// Rendered for real (off-screen window): the sheet lays out, and "Do the
  /// same for the other N" (an AppKit checkbox) appears only while clashes
  /// remain. SwiftUI's push buttons are not NSButtons and an off-screen test
  /// process has no accessibility tree, so which buttons show is covered by
  /// `choices(for:)` and `defaultChoice(for:)` above.
  func testTheSheetRendersAndOffersTheRestOnlyWhileClashesRemain() async throws {
    func render(_ conflicts: [Conflict]) async -> (height: CGFloat, checkboxes: Int) {
      let plan = OperationPlan(
        kind: .copy, destination: URL(fileURLWithPath: "/dst"), steps: [],
        conflicts: conflicts, rejected: [], totalItems: conflicts.count)
      let hosting = NSHostingView(
        rootView: ConflictSheetView(pending: PendingOperation(plan: plan) { _ in }))
      let window = hostOffScreen(hosting, size: NSSize(width: 520, height: 400))
      defer { window.close() }
      func checkboxes(in view: NSView) -> Int {
        if let button = view as? NSButton {
          return button.allowsMixedState || button.state != .mixed ? 1 : 0
        }
        return view.subviews.reduce(0) { count, child in count + checkboxes(in: child) }
      }
      _ = await waitUntil(.seconds(2)) {
        hosting.layoutSubtreeIfNeeded()
        return hosting.fittingSize.height > 150
      }
      return (hosting.fittingSize.height, checkboxes(in: hosting))
    }
    let two = await render([
      conflict("a.txt", existing: (100, 1), incoming: (300, 3)), conflict("b.txt"),
    ])
    XCTAssertGreaterThan(two.height, 150, "the cards are laid out")
    XCTAssertEqual(two.checkboxes, 1, "one more clash: the checkbox is offered")
    let one = await render([conflict("a.txt")])
    XCTAssertEqual(one.checkboxes, 0, "the last clash: nothing to apply it to")
  }
}
