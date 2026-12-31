import XCTest

/// Permissions, flags and ACLs, on files the test owns in its sandbox.
final class PermissionsTests: XCTestCase {
  var sandbox: Sandbox!
  let service = PermissionService()
  let ops = FileOperations()

  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() {
    // A test may leave something locked or unreadable: undo that before the sandbox goes.
    if let enumerator = FileManager.default.enumerator(
      at: sandbox.root, includingPropertiesForKeys: nil)
    {
      for case let url as URL in enumerator {
        lchflags(url.path, 0)
        lchmod(url.path, 0o755)
      }
    }
    sandbox.tearDown()
  }

  private func mode(of url: URL) -> String {
    var info = stat()
    lstat(url.path, &info)
    return POSIXMode(rawValue: UInt16(info.st_mode & 0o7777)).octal
  }

  func testModeBitsRoundTripAndShowAsOctal() throws {
    let file = try sandbox.file("f.txt")
    try check(lchmod(file.path, 0o644))
    let record = try service.apply(.mode(.execute, for: .owner, on: true), to: file)
    XCTAssertEqual(record.before.mode.octal, "644")
    XCTAssertEqual(record.after.mode.octal, "744")
    XCTAssertEqual(mode(of: file), "744")
    let cleared = try service.apply(.mode(.read, for: .others, on: false), to: file)
    XCTAssertEqual(cleared.after.mode.symbolic, "rwxr-----")
    XCTAssertEqual(POSIXMode(rawValue: 0o4755).octal, "4755", "special bits add a fourth digit")
    XCTAssertEqual(
      POSIXMode(rawValue: 0o644).described, "rw-r--r-- (644)", "letters first, then the number")
    XCTAssertEqual(POSIXMode(rawValue: 0o4755).symbolic, "rwsr-xr-x", "setuid with execute: s")
    XCTAssertEqual(POSIXMode(rawValue: 0o2644).symbolic, "rw-r-Sr--", "setgid without execute: S")
    XCTAssertEqual(POSIXMode(rawValue: 0o1777).described, "rwxrwxrwt (1777)", "sticky: t")
    XCTAssertEqual(POSIXMode(rawValue: 0o1776).symbolic, "rwxrwxrwT")
    XCTAssertTrue(POSIXMode(rawValue: 0o4755).hasSetUserID)
  }

  func testChangingASymbolicLinkLeavesItsTargetAlone() throws {
    let target = try sandbox.file("target.txt")
    try check(lchmod(target.path, 0o644))
    let link = sandbox.root.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "target.txt")
    let read = try service.read(link)
    XCTAssertTrue(read.isSymbolicLink)
    _ = try service.apply(.mode(.write, for: .others, on: true), to: link)
    XCTAssertEqual(mode(of: target), "644", "lchmod changed the link, not the file it points to")
    _ = try service.apply(.flag(.locked, on: true), to: link)
    XCTAssertFalse(try service.read(target).isLocked)
    _ = try service.apply(.flag(.locked, on: false), to: link)
  }

  func testFlagsRoundTrip() throws {
    let file = try sandbox.file("doc.txt")
    let hidden = try service.apply(.flag(.hidden, on: true), to: file)
    XCTAssertTrue(hidden.after.flags.contains(.hidden))
    // A fresh URL: resource values are cached per URL instance.
    XCTAssertEqual(
      (try URL(fileURLWithPath: file.path).resourceValues(forKeys: [.isHiddenKey])).isHidden, true)
    let locked = try service.apply(.flag(.locked, on: true), to: file)
    XCTAssertTrue(locked.after.flags.contains(.locked))
    XCTAssertEqual(PermissionService.lockedItems(among: [file]), [file])
    XCTAssertEqual(try service.read(file).isLocked, true)
    let unlocked = try service.apply(.flag(.locked, on: false), to: file)
    XCTAssertFalse(unlocked.after.flags.contains(.locked))
    let extensionHidden = try service.apply(.hideExtension(true), to: file)
    XCTAssertTrue(extensionHidden.after.hidesExtension)
    XCTAssertEqual(
      (try URL(fileURLWithPath: file.path).resourceValues(forKeys: [.hasHiddenExtensionKey]))
        .hasHiddenExtension, true)
    XCTAssertFalse(try service.apply(.hideExtension(false), to: file).after.hidesExtension)
  }

  func testALockedFileRefusesRenameUntilUnlocked() throws {
    let file = try sandbox.file("locked.txt")
    _ = try service.apply(.flag(.locked, on: true), to: file)
    XCTAssertThrowsError(try ops.rename(file, to: "renamed.txt"))
    XCTAssertTrue(sandbox.exists(file))
    _ = try service.apply(.flag(.locked, on: false), to: file)
    XCTAssertEqual(try ops.rename(file, to: "renamed.txt").lastPathComponent, "renamed.txt")
  }

  func testACLEntriesAreAddedRemovedAndListed() throws {
    let file = try sandbox.file("shared.txt")
    let me = try XCTUnwrap(Principal.user(getuid()))
    let everyone = try XCTUnwrap(Principal.everyone)
    XCTAssertEqual(everyone.name, "everyone")
    XCTAssertEqual(everyone.kind, .group)
    let entries = [
      ACLEntry(principal: me, rights: [.read, .write]),
      ACLEntry(principal: everyone, allow: false, rights: [.delete]),
    ]
    let record = try service.apply(.acl(ACL(entries: entries)), to: file)
    XCTAssertEqual(record.after.acl.entries, entries)
    let read = try service.read(file).snapshot.acl
    XCTAssertEqual(read.entries.map(\.principal.name), [me.name, "everyone"])
    XCTAssertEqual(read.entries[1].allow, false)
    XCTAssertEqual(read.entries[0].description, "user:\(me.displayName) allow read,write")

    let removed = try service.apply(.acl(.empty), to: file)
    XCTAssertTrue(removed.after.acl.isEmpty)
    XCTAssertTrue(try service.read(file).snapshot.acl.isEmpty)
  }

  func testInheritanceFlagsSurviveOnFoldersAndAreDroppedForFiles() throws {
    let folder = try sandbox.dir("shared")
    let me = try XCTUnwrap(Principal.user(getuid()))
    let entry = ACLEntry(
      principal: me, rights: [.read, .execute], inheritance: [.fileInherit, .directoryInherit])
    let onlyInherit = ACLEntry(principal: me, rights: [.write], inheritance: [.onlyInherit])
    let acl = ACL(entries: [entry, onlyInherit])
    let record = try service.apply(.acl(acl), to: folder)
    XCTAssertEqual(record.after.acl, acl)
    XCTAssertEqual(acl.forFile.entries, [ACLEntry(principal: me, rights: [.read, .execute])])
  }

  func testUndoRestoresModeFlagsAndACLExactly() throws {
    let file = try sandbox.file("u.txt")
    try check(lchmod(file.path, 0o640))
    let me = try XCTUnwrap(Principal.user(getuid()))
    var change = PermissionChange.mode(.execute, for: .owner, on: true)
    change.flagsSet = [.hidden, .locked]
    change.acl = ACL(entries: [ACLEntry(principal: me, rights: [.read])])
    change.hidesExtension = true
    let record = try service.apply(change, to: file)
    XCTAssertTrue(record.after.flags.contains(.locked))

    var stack = UndoStack()
    stack.push(.permissions(title: "Permissions", [record]))
    try stack.undo(using: ops)
    let restored = try service.read(file).snapshot
    XCTAssertEqual(restored, record.before, "mode, flags, extension bit and ACL are all back")
    XCTAssertEqual(stack.redoTitle, "Permissions")
    try stack.redo(using: ops)
    XCTAssertEqual(try service.read(file).snapshot, record.after)
  }

  func testUndoOfSeveralItemsReportsThePartThatCouldNotBeRestored() throws {
    let a = try sandbox.file("a.txt")
    let b = try sandbox.file("b.txt")
    let records = try [a, b].map {
      try service.apply(.mode(.write, for: .others, on: true), to: $0)
    }
    try FileManager.default.removeItem(at: b)
    var stack = UndoStack()
    stack.push(.permissions(title: "Permissions", records))
    XCTAssertThrowsError(try stack.undo(using: ops)) { error in
      guard case UndoError.partial(let inverse, _, let failed, _) = error else {
        return XCTFail("\(error)")
      }
      XCTAssertEqual(failed, b)
      XCTAssertNil(inverse, "b was first in reverse order; nothing was restored yet")
    }
    XCTAssertEqual(mode(of: a), "646", "a was not touched after the failure")
    try stack.undo(using: ops)
    XCTAssertEqual(mode(of: a), "644", "a is undone by the next press")
    XCTAssertFalse(stack.canUndo)
  }

  func testEnclosedApplySkipsLinksReportsUnreadableChildrenAndStopsOnCancel() async throws {
    let root = try sandbox.dir("tree")
    let inner = try sandbox.dir("inner", in: root)
    let file = try sandbox.file("f.txt", in: inner)
    let outside = try sandbox.file("outside.txt")
    try check(lchmod(outside.path, 0o644))
    let link = root.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: outside.path)
    let sealed = try sandbox.dir("sealed", in: root)
    try sandbox.file("secret.txt", in: sealed)
    try check(lchmod(sealed.path, 0o000))

    let change = PermissionChange.mode(.write, for: .others, on: true)
    let seen = LockedList<String>()
    let outcome = service.applyToEnclosed(folders: change, files: change, in: root) { _, name in
      seen.append(name)
    }
    XCTAssertEqual(mode(of: file), "646")
    XCTAssertEqual(mode(of: inner), "757")
    XCTAssertEqual(mode(of: outside), "644", "the link was not followed")
    XCTAssertTrue(
      outcome.records.contains { $0.url.lastPathComponent == "sealed" },
      "the unreadable folder's own bits still change")
    XCTAssertEqual(
      outcome.failures.count, 1, "its contents could not be listed: reported, not fatal")
    XCTAssertFalse(outcome.cancelled)
    XCTAssertTrue(seen.items.contains("f.txt"))
    XCTAssertEqual(service.enclosedItemCount(of: inner), 1)

    // Cancelled from inside, before the walk starts: no window to hit.
    let cancelled = await Task.detached { [service] () -> PermissionService.EnclosedOutcome in
      withUnsafeCurrentTask { $0?.cancel() }
      return service.applyToEnclosed(folders: change, files: change, in: root) { _, _ in }
    }.value
    XCTAssertTrue(cancelled.cancelled)
    XCTAssertTrue(cancelled.records.isEmpty)
  }

  func testSummaryAggregatesAMixedSelection() throws {
    let a = try sandbox.file("a.txt")
    let b = try sandbox.file("b.txt")
    try check(lchmod(a.path, 0o644))
    try check(lchmod(b.path, 0o600))
    _ = try service.apply(.flag(.hidden, on: true), to: b)
    let summary = PermissionsSummary([try service.read(a), try service.read(b)])
    XCTAssertEqual(summary.count, 2)
    XCTAssertEqual(summary.bit(.read, for: .owner), .on)
    XCTAssertEqual(summary.bit(.read, for: .group), .mixed)
    XCTAssertEqual(summary.bit(.execute, for: .owner), .off)
    XCTAssertEqual(summary.flag(.hidden), .mixed)
    XCTAssertEqual(summary.flag(.locked), .off)
    XCTAssertNil(summary.octal, "different modes show no single number")
    XCTAssertEqual(summary.ownerName, try service.read(a).ownerName)
    XCTAssertTrue(summary.canChange)
    XCTAssertEqual(PermissionsSummary([try service.read(a)]).octal, "644")
    XCTAssertEqual(PermissionsSummary([]).canChange, false)
  }

  func testItemsOwnedBySomeoneElseCannotBeChanged() throws {
    let system = URL(fileURLWithPath: "/bin/ls")  // read-only probe of a root-owned file
    let read = try service.read(system)
    XCTAssertEqual(read.ownerName, "root")
    XCTAssertFalse(read.canChange)
    XCTAssertThrowsError(try service.apply(.mode(.write, for: .others, on: true), to: system)) {
      error in
      XCTAssertEqual(error as? PermissionError, .notPermitted(system))
    }
    XCTAssertEqual(
      PermissionError.notPermitted(system).errorDescription,
      String(localized: "Only the owner can change permissions."))
  }

  func testTheUsersOwnAccessFollowsTheBits() throws {
    let file = try sandbox.file("access.txt")
    let cases: [(mode: mode_t, read: Bool, write: Bool)] = [
      (0o644, true, true), (0o444, true, false),
      (0o222, false, true), (0o000, false, false),
    ]
    for expected in cases {
      try check(lchmod(file.path, expected.mode))
      let access = try service.read(file).access
      XCTAssertEqual(
        access, UserAccess(canRead: expected.read, canWrite: expected.write),
        String(expected.mode, radix: 8))
    }
  }

  func testChangeAlgebra() {
    let snapshot = PermissionSnapshot(
      mode: POSIXMode(rawValue: 0o644), flags: [.hidden], hidesExtension: false)
    var change = PermissionChange.mode(.execute, for: .owner, on: true)
    change.flagsClear = [.hidden]
    change.flagsSet = [.locked]
    let applied = change.applied(to: snapshot)
    XCTAssertEqual(applied.mode.octal, "744")
    XCTAssertEqual(applied.flags, [.locked])
    XCTAssertTrue(PermissionChange().isEmpty)
  }

  private func check(_ status: Int32) throws {
    guard status == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
  }

  func testAFailedACLStepReadsAsASentence() {
    let error = PermissionService.aclFailure(
      URL(fileURLWithPath: "/x/report.pdf"), step: "acl_init")
    let text = error.localizedDescription
    XCTAssertTrue(text.contains("report.pdf"), text)
    XCTAssertFalse(text.contains("acl_"), "no C function names for the user")
  }

  /// Listings ask for owner names from many threads at once; the cache must
  /// hold up (a read outside its lock crashed the test runner once).
  func testOwnerNamesAreSafeFromManyThreads() {
    let me = getuid()
    DispatchQueue.concurrentPerform(iterations: 2_000) { index in
      let uid = index.isMultiple(of: 2) ? me : UInt32(60_000 + index)
      _ = PrincipalNames.user(uid)
      _ = PrincipalNames.group(UInt32(index % 50))
    }
    XCTAssertEqual(PrincipalNames.user(me), NSUserName())
    XCTAssertNil(PrincipalNames.user(4_000_000_000), "an unknown id stays unknown")
  }

  /// An item of a server has a path as well; the file at that path on this
  /// Mac is another one, and "Unlock and Continue" must not reach it.
  func testAServerItemIsNeverTakenForTheLocalFileAtItsPath() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Data("x".utf8).write(to: file)
    defer {
      lchflags(file.path, 0)
      try? FileManager.default.removeItem(at: file)
    }
    XCTAssertEqual(lchflags(file.path, UInt32(UF_IMMUTABLE)), 0)
    let remote = try XCTUnwrap(URL(string: "davs://cloud.example.com" + file.path))
    XCTAssertEqual(remote.path, file.path)
    XCTAssertEqual(PermissionService.lockedItems(among: [remote, file]), [file])
  }
}
