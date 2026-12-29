import XCTest

/// The switch "Make Ocelot the default file manager" against a made-up system:
/// a test never changes the user's own handlers.
@MainActor
final class DefaultFileManagerTests: XCTestCase {
  private nonisolated static let ocelot = "app.test.ocelot"
  private nonisolated static let finder = "com.apple.finder"

  /// What the system holds, and whether it hands the folders over.
  private final class FakeSystem {
    var folderHandler = DefaultFileManagerTests.finder
    var fileViewer: String?
    var previousHandler: String?
    var protectsFolders = false
    var refusesFileViewer = false
    var givenBackTo: [String] = []
  }

  private func system(_ fake: FakeSystem) -> DefaultFileManagerService.System {
    DefaultFileManagerService.System(
      bundleID: Self.ocelot,
      previousHandler: { fake.previousHandler },
      rememberHandler: { fake.previousHandler = $0 },
      folderHandler: { fake.folderHandler },
      fileViewer: { fake.fileViewer },
      takeFolders: { completion in
        if fake.protectsFolders {
          completion(CocoaError(.fileReadUnknown))
        } else {
          fake.folderHandler = Self.ocelot
          completion(nil)
        }
      },
      giveFolders: { handler in
        fake.givenBackTo.append(handler)
        if fake.protectsFolders { return "refused" }
        fake.folderHandler = handler
        return nil
      },
      setFileViewer: { if !fake.refusesFileViewer { fake.fileViewer = $0 } })
  }

  private func setDefault(
    _ enabled: Bool, _ fake: FakeSystem
  ) async -> (status: DefaultFileManagerService.Status, error: String?) {
    await withCheckedContinuation { continuation in
      DefaultFileManagerService.setDefault(enabled, in: system(fake)) { status, error in
        continuation.resume(returning: (status, error))
      }
    }
  }

  func testBothRolesAreTakenAndGivenBackToThePreviousHandler() async {
    let fake = FakeSystem()
    fake.folderHandler = "com.example.files"
    let on = await setDefault(true, fake)
    XCTAssertEqual(on.status, .init(handlesFolders: true, isFileViewer: true))
    XCTAssertFalse(on.status.finderKeepsFolders)
    XCTAssertNil(on.error)

    let off = await setDefault(false, fake)
    XCTAssertFalse(off.status.isDefault)
    XCTAssertNil(off.error)
    XCTAssertEqual(fake.folderHandler, "com.example.files")
  }

  func testProtectedFoldersAreAStateNotAnError() async {
    let fake = FakeSystem()
    fake.protectsFolders = true
    let on = await setDefault(true, fake)
    XCTAssertTrue(on.status.isDefault, "“Show in Finder” comes to Ocelot")
    XCTAssertTrue(on.status.finderKeepsFolders)
    XCTAssertNil(on.error)

    let off = await setDefault(false, fake)
    XCTAssertFalse(off.status.isDefault)
    XCTAssertFalse(off.status.finderKeepsFolders)
    XCTAssertNil(off.error)
    XCTAssertEqual(fake.givenBackTo, [], "Ocelot gives back only a role it holds")
  }

  func testAnErrorIsShownWhenNeitherRoleIsTaken() async {
    let fake = FakeSystem()
    fake.protectsFolders = true
    fake.refusesFileViewer = true
    let on = await setDefault(true, fake)
    XCTAssertFalse(on.status.isDefault)
    XCTAssertNotNil(on.error, "the switch goes back off, and the user learns why")
  }

  func testARoleThatCannotBeGivenBackIsReported() async {
    let fake = FakeSystem()
    _ = await setDefault(true, fake)
    fake.protectsFolders = true
    let off = await setDefault(false, fake)
    XCTAssertEqual(off.error, "refused")
    XCTAssertTrue(off.status.handlesFolders)
    XCTAssertEqual(fake.givenBackTo, [Self.finder])
  }
}
