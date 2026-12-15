import XCTest

/// Permissions and flags from the pane's side: the Info panel
/// model, the lose-access question, Lock/Unlock and the locked-item pre-flight.
@MainActor
final class PermissionsEditingTests: XCTestCase {
  var harness: PaneHarness!
  var trashed: [URL] = []
  let service = PermissionService()

  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() {
    for url in trashed {
      lchflags(url.path, 0)
      try? FileManager.default.removeItem(at: url)
    }
    if let enumerator = FileManager.default.enumerator(
      at: harness.root, includingPropertiesForKeys: nil)
    {
      for case let url as URL in enumerator {
        lchflags(url.path, 0)
        lchmod(url.path, 0o755)
      }
    }
    harness.tearDown()
  }

  func testTheEditorAggregatesASelectionAndKnowsWhatCannotBeChanged() async throws {
    let a = try harness.file("a.txt")
    let b = try harness.file("b.txt")
    try check(lchmod(a.path, 0o644))
    try check(lchmod(b.path, 0o600))
    let link = harness.root.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "a.txt")
    let editor = PermissionsEditor()
    await editor.load([a, b, link])
    let summary = try XCTUnwrap(editor.summary)
    XCTAssertEqual(summary.count, 2, "the link is left out")
    XCTAssertEqual(summary.bit(.read, for: .group), .mixed)
    XCTAssertTrue(summary.canChange)
    XCTAssertNil(editor.failure)

    await editor.load([URL(fileURLWithPath: "/bin/ls")])  // read-only probe of a root-owned file
    XCTAssertEqual(editor.summary?.canChange, false)
    XCTAssertEqual(editor.summary?.ownerName, "root")

    await editor.load([harness.root.appendingPathComponent("missing")])
    XCTAssertNil(editor.summary)
    XCTAssertNotNil(editor.failure)
  }

  func testEditsWaitForApplyAndBecomeOneUndoStep() async throws {
    let file = try harness.file("doc.txt")
    try check(lchmod(file.path, 0o644))
    let pane = await harness.pane()
    let permissions = [try service.read(file)]
    let draft = PermissionsDraft()

    draft.setLevel(.readWrite, for: .others, of: permissions)
    draft.setFlag(.hidden, on: true)
    XCTAssertEqual(mode(of: file), "644", "nothing is written before Apply")
    XCTAssertTrue(draft.hasChanges(for: permissions))
    XCTAssertEqual(
      draft.preview(permissions[0]).mode.octal, "646", "the panel shows what Apply will do")
    XCTAssertEqual(
      draft.changeLines(for: permissions),
      [
        "\(String(localized: "Everyone")): \(AccessLevel.readWrite.title)",
        "\(String(localized: "Hidden")): \(String(localized: "on"))",
      ])

    pane.applyDraft(draft, to: permissions)
    XCTAssertFalse(draft.hasChanges(for: permissions), "applied drafts are cleared")
    let settled = await waitUntil { pane.permissionsVersion == 1 && !pane.isMutating }
    XCTAssertTrue(settled)
    XCTAssertEqual(mode(of: file), "646")
    XCTAssertTrue(try service.read(file).flags.contains(.hidden))
    XCTAssertEqual(
      harness.undo.undoMenuTitle, String(localized: "Undo \(String(localized: "Permissions"))"))

    await harness.undo.undo()
    XCTAssertEqual(mode(of: file), "644", "one Undo restores mode and flag together")
    XCTAssertFalse(try service.read(file).flags.contains(.hidden))
  }

  func testResetForgetsTheDraftAndTheSameLevelIsNoChange() throws {
    let file = try harness.file("doc.txt")
    try check(lchmod(file.path, 0o644))
    let permissions = [try service.read(file)]
    let draft = PermissionsDraft()
    draft.setLevel(.readOnly, for: .group, of: permissions)  // group already has Read only
    draft.setHidesExtension(false)  // already off
    XCTAssertFalse(draft.hasChanges(for: permissions), "Apply stays disabled: nothing would change")

    draft.setLevel(.noAccess, for: .others, of: permissions)
    XCTAssertTrue(draft.hasChanges(for: permissions))
    draft.reset()
    XCTAssertFalse(draft.hasChanges(for: permissions))
    XCTAssertEqual(draft.preview(permissions[0]), permissions[0].snapshot)
  }

  func testOnlyRealChangesAreCountedAndHighlighted() throws {
    let file = try harness.file("doc.txt")
    try check(lchmod(file.path, 0o644))
    let permissions = [try service.read(file)]
    let draft = PermissionsDraft()
    draft.setLevel(.readOnly, for: .group, of: permissions)  // already read-only
    draft.setFlag(.hidden, on: false)  // already off
    XCTAssertEqual(
      draft.changeLines(for: permissions), [], "edits that change nothing are not changes")
    XCTAssertFalse(draft.isModePending(in: permissions))
    XCTAssertFalse(draft.isFlagPending(.hidden, in: permissions))
    XCTAssertTrue(SharingRow.pendingIDs(for: permissions, draft: draft).isEmpty)

    draft.setLevel(.noAccess, for: .others, of: permissions)
    draft.setFlag(.locked, on: true)
    XCTAssertEqual(draft.changeLines(for: permissions).count, 2)
    XCTAssertTrue(draft.isModePending(in: permissions), "the Mode line turns accent")
    XCTAssertTrue(draft.isFlagPending(.locked, in: permissions))
    XCTAssertFalse(draft.isFlagPending(.hidden, in: permissions))
    XCTAssertEqual(SharingRow.pendingIDs(for: permissions, draft: draft), ["posix-others"])

    let everyone = try XCTUnwrap(Principal.everyone)
    draft.acl = ACL(entries: [ACLEntry(principal: everyone, rights: AccessLevel.readRights)])
    XCTAssertEqual(
      SharingRow.pendingIDs(for: permissions, draft: draft), ["posix-others", "acl-0"],
      "a new entry is pending too")
    XCTAssertEqual(draft.changeLines(for: permissions).count, 3)
    XCTAssertEqual(
      PermissionsSummary(
        permissions.map { item in
          var preview = item
          preview.snapshot = draft.preview(item)
          return preview
        }
      ).modeDescription, "rw-r----- (640)")
  }

  func testYouCannotTakeAwayYourOwnReadAccess() async throws {
    let folder = try harness.dir("mine")
    try check(lchmod(folder.path, 0o755))
    let pane = await harness.pane()
    let permissions = [try service.read(folder)]
    XCTAssertTrue(permissions[0].isOwnedByCurrentUser)
    let draft = PermissionsDraft()

    for level in [AccessLevel.noAccess, .writeOnly] {
      draft.setLevel(level, for: .owner, of: permissions)
      XCTAssertNotNil(draft.refusal, "\(level.title) on your own row is refused")
      XCTAssertFalse(draft.hasChanges(for: permissions))
    }
    draft.setLevel(.readOnly, for: .owner, of: permissions)
    XCTAssertNil(draft.refusal, "read-only for yourself is fine")
    XCTAssertEqual(
      draft.preview(permissions[0]).mode.octal, "555", "a folder keeps search with read")
    draft.setLevel(.noAccess, for: .others, of: permissions)
    XCTAssertNil(draft.refusal, "others may lose access")

    // Someone else's item: the owner row is theirs, not yours.
    var foreign = permissions[0]
    foreign.ownerID = geteuid() &+ 1
    XCTAssertNil(PermissionsDraft.lockOutIssue(.noAccess, for: .owner, of: [foreign]))
    pane.applyDraft(draft, to: permissions)
    let settled = await waitUntil { pane.permissionsVersion == 1 && !pane.isMutating }
    XCTAssertTrue(settled)
    XCTAssertEqual(mode(of: folder), "550")
  }

  func testOneLevelMeansTheRightBitsForFilesAndFoldersAlike() throws {
    let file = try harness.file("f.txt")
    let folder = try harness.dir("d")
    try check(lchmod(file.path, 0o600))
    try check(lchmod(folder.path, 0o700))
    let permissions = [try service.read(file), try service.read(folder)]
    let draft = PermissionsDraft()
    draft.setLevel(.readOnly, for: .others, of: permissions)
    XCTAssertEqual(draft.preview(permissions[0]).mode.octal, "604", "a file gets r")
    XCTAssertEqual(draft.preview(permissions[1]).mode.octal, "705", "a folder gets r and x")
    let rows = SharingRow.rows(for: permissions, draft: draft)
    XCTAssertEqual(rows.count, 3, "no ACL rows for several items")
    XCTAssertEqual(rows[2].level, .readOnly)
    XCTAssertEqual(rows[1].level, .noAccess)
  }

  func testLockUnlockCommandFollowsTheSelectionAndAppliesToAllOfIt() async throws {
    let a = try harness.file("a.txt")
    let b = try harness.file("b.txt")
    let pane = await harness.pane()
    let registry = CommandRegistry()
    registry.registerBuiltins(undo: harness.undo, windowOpener: WindowOpener())
    pane.selection = [a.path, b.path]
    XCTAssertEqual(registry.title(for: .toggleLock, pane: pane), String(localized: "Lock"))
    XCTAssertTrue(registry.isEnabled(.toggleLock, pane: pane))

    registry.perform(.toggleLock, pane: pane)
    let allLocked = await waitUntil { pane.items.allSatisfy(\.isLocked) }
    XCTAssertTrue(allLocked)
    XCTAssertEqual(registry.title(for: .toggleLock, pane: pane), String(localized: "Unlock"))
    XCTAssertEqual(
      harness.undo.undoMenuTitle, String(localized: "Undo \(String(localized: "Lock"))"))
    pane.selection = [a.path]
    XCTAssertEqual(registry.title(for: .toggleLock, pane: pane), String(localized: "Unlock"))

    await harness.undo.undo()
    // the app reloads panes after an undo (undo.onDidApply); the harness does not
    await pane.reloadAndWait()
    XCTAssertTrue(pane.items.allSatisfy { !$0.isLocked }, "one undo unlocks both")
    XCTAssertEqual(
      registry.title(for: .toggleLock), String(localized: "Lock"), "without a pane the static title"
    )
    let contextMenu = CommandSection.allCases.flatMap { registry.contextCommands(in: $0) }.map(\.id)
    XCTAssertFalse(
      contextMenu.contains(.toggleLock),
      "Lock / Unlock lives in the File menu and Properties, not in the context menu")
    XCTAssertTrue(
      contextMenu.contains(.quickLook), "Quick Look: Space, the File menu and the context menu")
    XCTAssertFalse(
      contextMenu.contains(.showOriginal), "Show Original: the File menu and Properties")
    XCTAssertEqual(registry.descriptor(for: .quickLook)?.section, .primary)
  }

  func testTrashingALockedFileAsksUnlocksAndUndoLocksItAgain() async throws {
    let file = try harness.file("locked.txt")
    _ = try service.apply(.flag(.locked, on: true), to: file)
    let pane = await harness.pane()
    pane.selection = [file.path]
    pane.trashSelection()
    let asked = await waitUntil { pane.lockedItemsPrompt != nil }
    XCTAssertTrue(asked)
    let prompt = try XCTUnwrap(pane.lockedItemsPrompt)
    XCTAssertEqual(prompt.locked, [file])
    XCTAssertFalse(prompt.canSkip, "the only item is locked: unlock or cancel")
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: file.path), "nothing happened before the answer")

    prompt.decide(.unlockAndContinue)
    pane.lockedItemsPrompt = nil
    let movedToTrash = await waitUntil {
      !FileManager.default.fileExists(atPath: file.path) && !pane.isMutating
    }
    XCTAssertTrue(movedToTrash)
    guard case .composite(_, let parts)? = harness.undo.stack.peekUndo() else {
      return XCTFail("one composite undo step")
    }
    XCTAssertEqual(parts.count, 2)
    if case .trash(let records) = parts[1] { trashed = records.map(\.trashed) }

    await harness.undo.undo()
    XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "back from the Trash")
    XCTAssertTrue(try service.read(file).isLocked, "and locked again")
    trashed = []
  }

  func testASecondLockedItemsQuestionWaitsForTheFirstAndRetiringAnswersIt() async throws {
    let locked = try harness.file("locked.txt")
    _ = try service.apply(.flag(.locked, on: true), to: locked)
    let pane = await harness.pane()
    let first = Task { await pane.unlockingIfNeeded([locked], title: "Move") }
    let asked = await waitUntil { pane.lockedItemsPrompt != nil }
    XCTAssertTrue(asked)
    let shown = pane.lockedItemsPrompt?.id
    let second = await pane.unlockingIfNeeded([locked], title: "Move")
    XCTAssertNil(second, "a repeated command while the question is up is refused, not queued")
    XCTAssertEqual(pane.lockedItemsPrompt?.id, shown, "the first question is still the one shown")
    pane.retire()
    let outcome = await first.value
    XCTAssertNil(
      outcome, "a retired pane answers its open question with cancel, so the caller returns")
    XCTAssertNil(pane.lockedItemsPrompt)
    lchflags(locked.path, 0)
  }

  func testMovingASelectionWithOneLockedItemCanSkipIt() async throws {
    let locked = try harness.file("locked.txt")
    let free = try harness.file("free.txt")
    _ = try service.apply(.flag(.locked, on: true), to: locked)
    let destination = try harness.dir("dst")
    let pane = await harness.pane()
    let move = Task { await pane.transfer([locked, free], kind: .move, into: destination) }
    let askedToMove = await waitUntil { pane.lockedItemsPrompt != nil }
    XCTAssertTrue(askedToMove)
    XCTAssertEqual(pane.lockedItemsPrompt?.canSkip, true)
    pane.lockedItemsPrompt?.decide(.skip)
    pane.lockedItemsPrompt = nil
    let record = await move.value
    XCTAssertEqual(record?.moved.map(\.from), [free])
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: locked.path), "skipped, untouched, still locked")
    XCTAssertTrue(try service.read(locked).isLocked)

    let cancelled = Task { await pane.transfer([locked], kind: .move, into: destination) }
    let askedAgain = await waitUntil { pane.lockedItemsPrompt != nil }
    XCTAssertTrue(askedAgain)
    pane.lockedItemsPrompt?.decide(.cancel)
    pane.lockedItemsPrompt = nil
    let nothing = await cancelled.value
    XCTAssertNil(nothing)
    XCTAssertTrue(FileManager.default.fileExists(atPath: locked.path))
  }

  func testHidingAnItemTakesItOutOfTheListingUntilHiddenFilesAreShown() async throws {
    let file = try harness.file("secret.txt")
    let pane = await harness.pane()
    XCTAssertEqual(pane.items.map(\.name), ["secret.txt"])
    pane.writePermissions(.flag(.hidden, on: true), to: [file], title: "Hidden")
    let hidden = await waitUntil { pane.items.isEmpty && !pane.isMutating }
    XCTAssertTrue(hidden)
    pane.includeHidden = true
    let shownAgain = await waitUntil { pane.items.map(\.name) == ["secret.txt"] }
    XCTAssertTrue(shownAgain)
    XCTAssertEqual(pane.items.first?.isHidden, true)
  }

  private func mode(of url: URL) -> String {
    var info = stat()
    lstat(url.path, &info)
    return POSIXMode(rawValue: UInt16(info.st_mode & 0o7777)).octal
  }

  private func check(_ status: Int32) throws {
    guard status == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
  }
}
