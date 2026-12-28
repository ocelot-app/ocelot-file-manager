import XCTest

/// Extract, Compress, deletions and renames run in a pane and take no slot of
/// the operation center; Quit has to ask for them all the same.
@MainActor
final class QuitDuringPaneWorkTests: XCTestCase {
  var harness: PaneHarness!
  var center: OperationCenter { harness.operations }

  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() { harness.tearDown() }

  /// Yields and never sleeps, so that work of a few milliseconds is seen.
  private func assertQuitAsks(
    during command: String, in pane: PaneModel, line: UInt = #line
  ) async {
    let deadline = ContinuousClock.now + stateDeadline
    while !pane.isMutating, ContinuousClock.now < deadline { await Task.yield() }
    XCTAssertTrue(pane.isMutating, "\(command) did not start", line: line)
    XCTAssertNotNil(center.quitWarning, command, line: line)
    let ended = await waitUntil { !pane.isMutating }
    XCTAssertTrue(ended, command, line: line)
    XCTAssertNil(center.quitWarning, "\(command) ended", line: line)
    XCTAssertNil(pane.alertMessage, command, line: line)
  }

  func testQuitAsksDuringCompressExtractTrashAndDelete() async throws {
    let folder = try harness.dir("src")
    for index in 0..<100 { try harness.file("f\(index).txt", in: folder) }
    let zip = try harness.zip(folder, as: "packed.zip")
    let pane = await harness.pane()

    pane.selection = [folder.path]
    pane.compressSelection()
    await assertQuitAsks(during: "Compress", in: pane)

    pane.selection = [zip.path]
    pane.extractSelectionHere()
    await assertQuitAsks(during: "Extract", in: pane)

    pane.selection = [zip.path]
    pane.requestTrash()
    await assertQuitAsks(during: "Move to Trash", in: pane)

    pane.selection = [folder.path]
    pane.requestPermanentDelete()
    pane.confirmPermanentDelete()
    await assertQuitAsks(during: "Delete Permanently", in: pane)
  }

  /// The original goes away object by object: a cut-short run leaves two folders.
  func testQuitAsksDuringARenameOfAServerFolder() async throws {
    let servers = RemoteServers(
      databaseURL: harness.folderViewDatabaseURL, credentials: InMemoryCredentialStore(),
      sessionConfiguration: { StubURLProtocol.configuration() })
    let server = RemoteServer(
      kind: .s3, name: "My Storage", address: "https://objects.example.com", user: "AK",
      region: "auto", bucket: "photos")
    try await servers.save(server, secret: "SK")
    let top = """
      <ListBucketResult><IsTruncated>false</IsTruncated>
      <CommonPrefixes><Prefix>Trip/</Prefix></CommonPrefixes></ListBucketResult>
      """
    StubURLProtocol.install { request in
      guard request.method == "GET" else { return StubURLProtocol.Reply(200) }
      let listsOneLevel = request.url.query?.contains("delimiter") == true
      return StubURLProtocol.Reply(200, xml: listsOneLevel ? top : S3ConditionsTests.trip)
    }
    let providers = ProviderRegistry(
      [LocalFileSystemProvider(), harness.archives] + servers.providers)
    let pane = harness.makePane(at: try XCTUnwrap(server.rootURL), providers: providers)
    defer { pane.retire() }
    let listed = await waitUntil { !pane.isLoading && pane.items.map(\.name) == ["Trip"] }
    XCTAssertTrue(listed)

    pane.selection = Set(pane.items.map(\.id))
    pane.beginRename()
    pane.commitRename("Journey")
    await assertQuitAsks(during: "Rename", in: pane)
    XCTAssertTrue(StubURLProtocol.requests.contains { $0.method == "DELETE" })
  }

  /// Two panes may each run a change; the first to end must not silence the other.
  func testQuitAsksUntilTheLastPaneIsDone() async throws {
    let first = await harness.pane()
    let second = await harness.pane()
    let gates = [TestGate(), TestGate()]
    let works = zip([first, second], gates).map { pane, gate in
      Task { await pane.performMutation(title: "Extract") { await gate.wait() } }
    }
    let running = await waitUntil { first.isMutating && second.isMutating }
    XCTAssertTrue(running)
    gates[0].release()
    await works[0].value
    XCTAssertNotNil(center.quitWarning)
    gates[1].release()
    await works[1].value
    XCTAssertNil(center.quitWarning)
  }

  /// Open waits for a temporary copy: quitting leaves nothing unfinished.
  func testQuitAsksNothingForWorkThatChangesNoFile() async throws {
    let pane = await harness.pane()
    let gate = TestGate()
    let work = Task {
      await pane.performMutation(title: "Open", changesFiles: false) { await gate.wait() }
    }
    let running = await waitUntil { pane.isMutating }
    XCTAssertTrue(running)
    XCTAssertNil(center.quitWarning)
    gate.release()
    await work.value
  }
}
