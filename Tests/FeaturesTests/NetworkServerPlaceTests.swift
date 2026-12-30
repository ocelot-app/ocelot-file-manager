import XCTest

/// Network ▸ a computer: its shares listed in the pane as folders, the
/// sign-in asked there, a share mounted when opened.
@MainActor
final class NetworkServerPlaceTests: XCTestCase {
  var harness: PaneHarness!
  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() { harness.tearDown() }

  /// What the stub server answers: a sign-in it accepts, and its shares.
  final class StubServer: @unchecked Sendable {
    private let lock = NSLock()
    // Guarded by `lock`.
    private var accepted: NetworkSignIn = .user(name: "member", password: "pw")
    let mountedFolder: URL

    init(mountedFolder: URL) { self.mountedFolder = mountedFolder }

    func list(signIn: NetworkSignIn) throws -> [FileItem] {
      lock.lock()
      let wanted = accepted
      lock.unlock()
      guard signIn == wanted else {
        throw NetworkServerError.signInRequired(
          guest: .offered, refused: signIn == .automatic ? nil : EAUTH, canUseAppleAccount: false)
      }
      let server = try XCTUnwrap(NetworkServer.serverURL(scheme: "smb", host: "nas.local"))
      return [
        NetworkShare(name: "member", mountPath: mountedFolder.path),
        NetworkShare(name: "Photos", mountPath: nil),
      ].compactMap { $0.item(onServer: server) }
    }
  }

  private func paneOnServer(_ stub: StubServer, signIns: NetworkSignIns) async throws -> PaneModel {
    let places = PlaceProvider(listServer: { _, _ in
      try stub.list(signIn: signIns.signIn(scheme: "smb", host: "nas.local"))
    })
    let registry = ProviderRegistry([LocalFileSystemProvider(), places])
    let place = try XCTUnwrap(PlaceURL.url(for: .server(scheme: "smb", host: "nas.local")))
    let pane = harness.makePane(at: place, providers: registry)
    pane.networkSignIns = signIns
    return pane
  }

  /// What a listing answers, switchable mid-test.
  final class Answers: @unchecked Sendable {
    private let lock = NSLock()
    // Guarded by `lock`.
    private var next: Result<NetFSShareLister.Listing, NetworkServerError>

    init(_ first: Result<NetFSShareLister.Listing, NetworkServerError>) { next = first }

    func set(_ answer: Result<NetFSShareLister.Listing, NetworkServerError>) {
      lock.lock()
      next = answer
      lock.unlock()
    }

    func list(_: URL, _: NetworkSignIn) throws -> NetFSShareLister.Listing {
      lock.lock()
      let answer = next
      lock.unlock()
      return try answer.get()
    }
  }

  /// A Mac that lists its shares only while one is mounted: what it listed
  /// once is shown the next time instead of the form, as shares to open
  /// (not mounted), with the bar saying it is not connected.
  func testASeenServerShowsItsRememberedSharesWhenItWantsASignIn() async throws {
    let listing = NetFSShareLister.Listing(
      shares: [
        NetworkShare(name: "member", mountPath: nil), NetworkShare(name: "Photos", mountPath: nil),
      ],
      connectedAs: .appleAccount)
    let answers = Answers(.success(listing))
    let signIns = NetworkSignIns(credentials: InMemoryCredentialStore())
    let lister = NetworkServerListing.lister(
      signIns: signIns, memory: NetworkShareMemory(fileURL: nil), list: { try answers.list($0, $1) }
    )
    let first = try await lister("smb", "mac.local")
    XCTAssertEqual(first.map(\.name), ["member", "Photos"])
    XCTAssertEqual(signIns.connection(scheme: "smb", host: "mac.local"), .appleAccount)

    answers.set(
      .failure(
        .signInRequired(guest: .refused(status: -5999), refused: nil, canUseAppleAccount: true))
    )
    let remembered = try await lister("smb", "mac.local")
    XCTAssertEqual(remembered.map(\.name), ["member", "Photos"])
    XCTAssertTrue(remembered.allSatisfy { !$0.url.isFileURL }, "shares to mount, not folders")
    XCTAssertEqual(
      signIns.connection(scheme: "smb", host: "mac.local"), .notConnected(canUseAppleAccount: true))
  }

  /// Memory never hides a wrong password or a server never seen: the form shows.
  func testRememberedSharesNeverHideARejectedSignInOrAnUnseenServer() async throws {
    let refused = NetworkServerError.signInRequired(
      guest: .offered, refused: nil, canUseAppleAccount: false)
    let answers = Answers(.failure(refused))
    let signIns = NetworkSignIns(credentials: InMemoryCredentialStore())
    let memory = NetworkShareMemory(fileURL: nil)
    let lister = NetworkServerListing.lister(
      signIns: signIns, memory: memory, list: { try answers.list($0, $1) })
    do {
      _ = try await lister("smb", "new.local")
      XCTFail("a server never seen asks")
    } catch {
      XCTAssertEqual(error as? NetworkServerError, refused)
    }
    await memory.remember(["member"], of: NetworkServer.signInKey(scheme: "smb", host: "mac.local"))
    signIns.set(
      .user(name: "a", password: "wrong"), scheme: "smb", host: "mac.local", remember: false)
    let wrong = NetworkServerError.signInRequired(
      guest: .offered, refused: EAUTH, canUseAppleAccount: true)
    answers.set(.failure(wrong))
    do {
      _ = try await lister("smb", "mac.local")
      XCTFail("a wrong password says so")
    } catch {
      XCTAssertEqual(error as? NetworkServerError, wrong)
    }
    XCTAssertEqual(signIns.signIn(scheme: "smb", host: "mac.local"), .automatic, "and is forgotten")
  }

  /// Guest chosen in Connect As… and turned away: the form says so (Guest
  /// can be tried again), the choice is dropped — the next listing is
  /// automatic and shows the remembered shares — and a password kept in the
  /// Keychain survives.
  func testAGuestTurnedAwayIsNoDeadEnd() async throws {
    let turnedAway = NetFSShareLister.error(
      after: [.init(connectedAs: .guest, status: -5999)], signIn: .guest,
      serverInfo: ["SupportsGuest": true])
    XCTAssertEqual(
      turnedAway,
      .signInRequired(guest: .refused(status: -5999), refused: nil, canUseAppleAccount: false))

    let credentials = InMemoryCredentialStore()
    let signIns = NetworkSignIns(credentials: credentials)
    signIns.set(.user(name: "a", password: "pw"), scheme: "smb", host: "mac.local", remember: true)
    signIns.set(.guest, scheme: "smb", host: "mac.local", remember: false)
    let memory = NetworkShareMemory(fileURL: nil)
    await memory.remember(["member"], of: NetworkServer.signInKey(scheme: "smb", host: "mac.local"))
    let answers = Answers(.failure(turnedAway))
    let lister = NetworkServerListing.lister(
      signIns: signIns, memory: memory, list: { try answers.list($0, $1) })
    do {
      _ = try await lister("smb", "mac.local")
      XCTFail("a guest turned away sees the form")
    } catch {
      XCTAssertEqual(error as? NetworkServerError, turnedAway)
    }
    XCTAssertEqual(
      signIns.signIn(scheme: "smb", host: "mac.local"), .user(name: "a", password: "pw"),
      "the guest choice is gone, the remembered password is not")

    signIns.forget(scheme: "smb", host: "mac.local")
    answers.set(
      .failure(
        .signInRequired(guest: .refused(status: -5999), refused: nil, canUseAppleAccount: true))
    )
    let next = try await lister("smb", "mac.local")
    XCTAssertEqual(next.map(\.name), ["member"], "the next listing is automatic")
  }

  /// The bar follows each listing: shown from memory it says Not connected;
  /// once a share is mounted and the list is live, how it got in.
  func testTheBarFollowsTheConnectionOfEachListing() async throws {
    let stub = StubServer(mountedFolder: try harness.dir("member"))
    let signIns = NetworkSignIns(credentials: InMemoryCredentialStore())
    signIns.set(
      .user(name: "member", password: "pw"), scheme: "smb", host: "nas.local", remember: false)
    signIns.noteConnected(.notConnected(canUseAppleAccount: true), scheme: "smb", host: "nas.local")
    let pane = try await paneOnServer(stub, signIns: signIns)
    defer { pane.retire() }
    let first = await waitUntil {
      pane.networkConnection == .notConnected(canUseAppleAccount: true)
    }
    XCTAssertTrue(first)
    signIns.noteConnected(.appleAccount, scheme: "smb", host: "nas.local")
    pane.reload()
    let live = await waitUntil { pane.networkConnection == .appleAccount }
    XCTAssertTrue(live, "the bar is not left saying Not connected")
  }

  /// The server names the Apple Account by a record nobody reads; a Mac says
  /// it takes the Apple Account through its Kerberos hints.
  func testTheAppleAccountIsNamedAndRecognised() throws {
    let account = try XCTUnwrap(
      try NetFSShareLister.attempts(for: .automatic, serverInfo: [:]).first)
    XCTAssertEqual(
      NetFSShareLister.connectedAs(account, user: "com.apple.idms.appleid.prd.001-abc"),
      .appleAccount)
    XCTAssertTrue(
      NetFSShareLister.offersAppleAccount([
        "MechTypesSupported": ["SPNEGOServerSupportsLKDC": "yes"]
      ]))
    XCTAssertTrue(
      NetFSShareLister.offersAppleAccount(["MechTypesSupported": ["SPNEGOServerSupportsLKDC": true]]
      ))
    XCTAssertFalse(NetFSShareLister.offersAppleAccount(["MechTypesSupported": ["x": "yes"]]))
    XCTAssertFalse(NetFSShareLister.offersAppleAccount(["MechTypesSupported": "yes"]))
    XCTAssertFalse(NetFSShareLister.offersAppleAccount([:]))
  }

  /// Sign In with Apple Account hands the server (no share) to the system,
  /// whose window chooses what to connect; then the shares are listed again.
  func testSigningInWithTheAppleAccountMountsTheServerThroughTheSystem() async throws {
    let stub = StubServer(mountedFolder: try harness.dir("member"))
    let signIns = NetworkSignIns(credentials: InMemoryCredentialStore())
    let pane = try await paneOnServer(stub, signIns: signIns)
    defer { pane.retire() }
    _ = await waitUntil { pane.loadError != nil }
    var mounted: [URL] = []
    pane.shareMounter = { url, signIn in
      XCTAssertEqual(signIn, .automatic)
      mounted.append(url)
      return .success([])
    }
    pane.networkSignInShown = true
    pane.signInWithAppleAccount()
    XCTAssertFalse(pane.networkSignInShown)
    let asked = await waitUntil { !mounted.isEmpty }
    XCTAssertTrue(asked)
    XCTAssertEqual(mounted.first?.absoluteString, "smb://nas.local/")
  }

  func testAServerAddressWithoutAShareOpensAsItsPlace() throws {
    let place = try XCTUnwrap(
      PaneModel.serverPlace(for: try XCTUnwrap(URL(string: "smb://nas.local"))))
    XCTAssertEqual(PlaceURL.place(of: place), .server(scheme: "smb", host: "nas.local"))
    XCTAssertNotNil(PaneModel.serverPlace(for: try XCTUnwrap(URL(string: "afp://mac.local/"))))
    XCTAssertNil(PaneModel.serverPlace(for: try XCTUnwrap(URL(string: "smb://nas.local/share"))))
    XCTAssertNil(PaneModel.serverPlace(for: try XCTUnwrap(URL(string: "nfs://nas.local/"))))
  }

  /// No automatic way in: the pane asks; the right password lists the shares.
  func testTheSignInIsAskedInThePaneAndThenTheSharesAreFolders() async throws {
    let stub = StubServer(mountedFolder: try harness.dir("member"))
    let signIns = NetworkSignIns(credentials: InMemoryCredentialStore())
    let pane = try await paneOnServer(stub, signIns: signIns)
    defer { pane.retire() }
    let asked = await waitUntil {
      pane.loadError == .signInRequired(guest: .offered, refused: nil, canUseAppleAccount: false)
    }
    XCTAssertTrue(asked)
    XCTAssertEqual(pane.title, "nas.local")
    XCTAssertTrue(pane.isNetworkServerView)

    pane.signIn(name: "member", password: "wrong", remember: false)
    let refused = await waitUntil {
      pane.loadError == .signInRequired(guest: .offered, refused: EAUTH, canUseAppleAccount: false)
    }
    XCTAssertTrue(refused, "a wrong password says so")

    pane.signIn(name: " member ", password: "pw", remember: false)
    let listed = await waitUntil { pane.loadError == nil && pane.items.count == 2 }
    XCTAssertTrue(listed)
    XCTAssertEqual(pane.items.map(\.name).sorted(), ["Photos", "member"])
    XCTAssertTrue(pane.items.allSatisfy(\.isDirectory), "shares are folders")
  }

  /// A mounted share is entered like a folder; another is mounted first,
  /// with the sign-in that listed it, then shown.
  func testOpeningASharesMountsItWithTheListingsSignIn() async throws {
    let mountedFolder = try harness.dir("member")
    let newMount = try harness.dir("Photos-mounted")
    let stub = StubServer(mountedFolder: mountedFolder)
    let signIns = NetworkSignIns(credentials: InMemoryCredentialStore())
    signIns.set(
      .user(name: "member", password: "pw"), scheme: "smb", host: "nas.local", remember: false)
    let pane = try await paneOnServer(stub, signIns: signIns)
    defer { pane.retire() }
    var mounted: [(URL, NetworkSignIn)] = []
    pane.shareMounter = { url, signIn in
      mounted.append((url, signIn))
      return .success([newMount])
    }
    _ = await waitUntil { pane.items.count == 2 }

    let photos = try XCTUnwrap(pane.items.first { $0.name == "Photos" })
    pane.open([photos.id])
    let arrived = await waitUntil {
      pane.currentURL.standardizedFileURL == newMount.standardizedFileURL
    }
    XCTAssertTrue(arrived)
    XCTAssertEqual(mounted.map(\.0.absoluteString), ["smb://nas.local/Photos"])
    XCTAssertEqual(mounted.map(\.1), [.user(name: "member", password: "pw")])

    pane.goBack()
    _ = await waitUntil { pane.items.count == 2 }
    let member = try XCTUnwrap(pane.items.first { $0.name == "member" })
    pane.open([member.id])
    let entered = await waitUntil {
      pane.currentURL.standardizedFileURL == mountedFolder.standardizedFileURL
    }
    XCTAssertTrue(entered)
    XCTAssertEqual(mounted.count, 1, "a mounted share is not mounted again")
  }

  /// A closed system sheet or a second click is not an error to show.
  func testACancelledMountShowsNoAlert() async throws {
    let stub = StubServer(mountedFolder: try harness.dir("member"))
    let signIns = NetworkSignIns(credentials: InMemoryCredentialStore())
    signIns.set(
      .user(name: "member", password: "pw"), scheme: "smb", host: "nas.local", remember: false)
    let pane = try await paneOnServer(stub, signIns: signIns)
    defer { pane.retire() }
    var calls = 0
    pane.shareMounter = { _, _ in
      calls += 1
      return .failure(calls == 1 ? .cancelled : .failed(status: EPIPE))
    }
    _ = await waitUntil { pane.items.count == 2 }
    let photos = try XCTUnwrap(pane.items.first { $0.name == "Photos" })
    pane.open([photos.id])
    _ = await waitUntil { calls == 1 }
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertNil(pane.alertMessage)
    pane.open([photos.id])
    let reported = await waitUntil { pane.alertMessage != nil }
    XCTAssertTrue(reported)
    XCTAssertEqual(pane.alertMessage, "The server closed the connection. Try again.")
  }

  func testTheNetworkHintAppearsOnlyWhenNothingCanBrowse() {
    let denied = "Local network access is off"
    XCTAssertNil(
      BonjourBrowser.visibleProblem(
        failures: ["_afpovertcp._tcp": denied], ready: ["_smb._tcp"], foundAny: true),
      "one waiting browser beside a working one says nothing")
    XCTAssertNil(
      BonjourBrowser.visibleProblem(failures: ["_nfs._tcp": denied], ready: [], foundAny: true),
      "a computer was found")
    XCTAssertEqual(
      BonjourBrowser.visibleProblem(failures: ["_smb._tcp": denied], ready: [], foundAny: false),
      denied)
  }

  /// Automatic asks nothing while the system can sign in by itself or the
  /// server lets guests in: the system's own sign-in first (an Apple
  /// Account, a ticket, a session already open), then the ways the server
  /// names, then guest; a guest-only server is only tried as guest.
  func testAutomaticTriesTheSystemsSignInThenGuestBeforeAsking() throws {
    func ways(_ info: [String: Any]) throws -> [String] {
      try NetFSShareLister.attempts(for: .automatic, serverInfo: info).map(\.logName)
    }
    let own = "the system's own sign-in"
    XCTAssertEqual(try ways(["SupportsGuest": true]), [own, "guest"], "no form first")
    XCTAssertEqual(
      try ways(["AuthenticationInfo": ["m": "k"], "SupportsKerberos": true, "SupportsGuest": true]),
      [own, "authentication info", "Kerberos", "guest"])
    XCTAssertEqual(try ways(["GuestOnly": true, "SupportsKerberos": true]), ["guest"])
    XCTAssertEqual(try ways([:]), [own])
    XCTAssertEqual(
      try NetFSShareLister.attempts(for: .user(name: "a", password: "b"), serverInfo: [:])
        .map(\.connectedAs), [.user("a")])
  }

  /// The system's own sign-in names no way in, so the system may reuse what
  /// it holds; every attempt keeps the system's sheets away.
  func testTheSystemsOwnSignInNamesNoWayAndNoAttemptShowsASheet() throws {
    let info: [String: Any] = ["SupportsKerberos": true, "SupportsGuest": true]
    let tries = try NetFSShareLister.attempts(for: .automatic, serverInfo: info)
    XCTAssertEqual(tries.first?.options.count, 1)
    for attempt in tries + (try NetFSShareLister.attempts(for: .guest, serverInfo: info)) {
      XCTAssertEqual(attempt.options["UIOption"] as? String, "NoUI")
    }
  }

  /// The bar names the account the server saw, but never a
  /// guest's or an oversized name.
  func testTheAccountTheServerSawIsShownWithinLimits() throws {
    let account = try XCTUnwrap(
      try NetFSShareLister.attempts(for: .automatic, serverInfo: ["SupportsKerberos": true]).first)
    let user = NetFSShareLister.user(inSessionInfo: ["MountedByUser": "someone@example.com"])
    XCTAssertEqual(NetFSShareLister.connectedAs(account, user: user), .user("someone@example.com"))
    XCTAssertEqual(NetFSShareLister.connectedAs(account, user: nil), .account)
    XCTAssertNil(
      NetFSShareLister.user(inSessionInfo: ["MountedByUser": "x", "MountedByGuest": true]))
    XCTAssertNil(
      NetFSShareLister.user(
        inSessionInfo: [
          "MountedByUser": String(repeating: "a", count: NetFSShareLister.maxUserLength + 1)
        ]))
    XCTAssertNil(NetFSShareLister.user(inSessionInfo: ["MountedByUser": 42]))
  }

  /// Once guests were turned away the form stops offering guest access
  /// (pressing it could only fail again) and says why it asks.
  func testAGuestTurnedAwayIsNotOfferedAgain() {
    typealias Failure = NetFSShareLister.Failure
    let guestOK: [String: Any] = ["SupportsGuest": true, "SupportsKerberos": true]
    let refused = NetFSShareLister.error(
      after: [
        Failure(connectedAs: .account, status: EAUTH), Failure(connectedAs: .guest, status: EACCES),
      ],
      signIn: .automatic, serverInfo: guestOK)
    XCTAssertEqual(
      refused,
      .signInRequired(guest: .refused(status: EACCES), refused: nil, canUseAppleAccount: false))
    let guestButtonFailed = NetFSShareLister.error(
      after: [Failure(connectedAs: .guest, status: EAUTH)], signIn: .guest, serverInfo: guestOK)
    XCTAssertEqual(
      guestButtonFailed,
      .signInRequired(guest: .refused(status: EAUTH), refused: nil, canUseAppleAccount: false))
    let wrongPassword = NetFSShareLister.error(
      after: [Failure(connectedAs: .user("a"), status: EAUTH)],
      signIn: .user(name: "a", password: "b"), serverInfo: guestOK)
    XCTAssertEqual(
      wrongPassword, .signInRequired(guest: .offered, refused: EAUTH, canUseAppleAccount: false))
    let noGuests = NetFSShareLister.error(
      after: [Failure(connectedAs: .user("a"), status: EAUTH)],
      signIn: .user(name: "a", password: "b"), serverInfo: [:])
    XCTAssertEqual(
      noGuests, .signInRequired(guest: .unavailable, refused: EAUTH, canUseAppleAccount: false))
    let dropped = NetFSShareLister.error(
      after: [Failure(connectedAs: .user("a"), status: EPIPE)],
      signIn: .user(name: "a", password: "b"), serverInfo: guestOK)
    XCTAssertEqual(dropped, .failed(status: EPIPE), "a network failure is not a wrong password")
    let noRight = NetFSShareLister.error(
      after: [Failure(connectedAs: .user("a"), status: EACCES)],
      signIn: .user(name: "a", password: "b"), serverInfo: guestOK)
    XCTAssertEqual(
      noRight, .signInRequired(guest: .offered, refused: EACCES, canUseAppleAccount: false),
      "the right password of an account without the right")
    XCTAssertEqual(
      noRight.errorDescription, NetworkStatus.message(for: EACCES), "and the text says so")
    let sharingOff = NetFSShareLister.error(
      after: [Failure(connectedAs: .account, status: ECONNREFUSED)], signIn: .automatic,
      serverInfo: guestOK)
    XCTAssertEqual(sharingOff, .failed(status: ECONNREFUSED), "no password helps here")
  }

  /// Only a wrong password is forgotten: an account that may not list the
  /// shares today keeps its secret.
  func testAnAccountWithoutTheRightKeepsItsRememberedPassword() async throws {
    for (status, isKept) in [(EACCES, true), (EPERM, true), (EAUTH, false)] {
      let signIns = NetworkSignIns(credentials: InMemoryCredentialStore())
      signIns.set(.user(name: "a", password: "b"), scheme: "smb", host: "nas", remember: true)
      let lister = NetworkServerListing.lister(
        signIns: signIns, memory: NetworkShareMemory(fileURL: nil)
      ) { _, signIn in
        throw NetFSShareLister.error(
          after: [.init(connectedAs: .user("a"), status: status)], signIn: signIn, serverInfo: [:])
      }
      _ = try? await lister("smb", "nas")
      let kept = signIns.signIn(scheme: "smb", host: "nas") != .automatic
      XCTAssertEqual(kept, isKept, "status \(status)")
    }
  }

  func testChoosingAWayInClosesConnectAs() async throws {
    let stub = StubServer(mountedFolder: try harness.dir("member"))
    let signIns = NetworkSignIns(credentials: InMemoryCredentialStore())
    signIns.set(
      .user(name: "member", password: "pw"), scheme: "smb", host: "nas.local", remember: false)
    signIns.noteConnected(.user("member"), scheme: "smb", host: "nas.local")
    let pane = try await paneOnServer(stub, signIns: signIns)
    defer { pane.retire() }
    _ = await waitUntil { pane.items.count == 2 }
    XCTAssertEqual(pane.networkConnection, .user("member"))
    pane.networkSignInShown = true
    pane.signInAsGuest()
    XCTAssertFalse(pane.networkSignInShown, "choosing a way in closes Connect As…")
  }

  /// Remember writes the Keychain, which may block on a prompt: this run's
  /// choice is in place at once, the stored copy lands shortly after.
  func testRememberingASignInReachesTheStoreOffTheCaller() async throws {
    let store = InMemoryCredentialStore()
    let signIns = NetworkSignIns(credentials: store)
    signIns.set(
      .user(name: "member", password: "pw"), scheme: "smb", host: "nas.local", remember: true)
    XCTAssertEqual(
      signIns.signIn(scheme: "smb", host: "nas.local"), .user(name: "member", password: "pw"))
    let id = NetworkSignIns.id(for: NetworkServer.signInKey(scheme: "smb", host: "nas.local"))
    let stored = await waitUntil { (try? store.secret(for: id)) != nil }
    XCTAssertTrue(stored)
    signIns.clearChoice(scheme: "smb", host: "nas.local")
    XCTAssertEqual(
      signIns.signIn(scheme: "smb", host: "nas.local"), .user(name: "member", password: "pw"),
      "read back once this run's choice is gone")
  }

  /// "Remember" that fails in the Keychain is said out loud, never swallowed.
  func testAFailedRememberIsReportedOnThePane() async throws {
    let stub = StubServer(mountedFolder: try harness.dir("mounted"))
    let signIns = NetworkSignIns(credentials: RefusingCredentialStore())
    let pane = try await paneOnServer(stub, signIns: signIns)
    defer { pane.retire() }
    _ = await waitUntil { !pane.isLoading }
    pane.signIn(name: "member", password: "pw", remember: true)
    let told = await waitUntil { pane.alertMessage?.contains("could not be remembered") ?? false }
    XCTAssertTrue(told, "\(pane.alertMessage ?? "nil")")
  }

  // MARK: Servers that never answer

  /// A server that never answers the listing: the pane reports a time-out
  /// instead of waiting forever, and lists again once the server answers.
  func testAServerThatNeverListsTimesOutAndRecovers() async throws {
    let held = DispatchSemaphore(value: 0)
    defer { held.signal() }  // frees the blocked worker thread
    let answers = Answers(.success(.init(shares: [], connectedAs: .guest)))
    let hanging = LockedFlag(true)
    let lister = NetworkServerListing.lister(
      signIns: NetworkSignIns(credentials: InMemoryCredentialStore()),
      memory: NetworkShareMemory(fileURL: harness.folderViewDatabaseURL),
      timeout: .milliseconds(200)
    ) { url, signIn in
      if hanging.value { held.wait() }
      return try answers.list(url, signIn)
    }
    do {
      _ = try await lister("smb", "nas.local")
      XCTFail("a server that never answers must time out")
    } catch FileSystemError.timedOut {
    }
    hanging.value = false
    let shares = try await lister("smb", "nas.local")
    XCTAssertTrue(shares.isEmpty, "the next listing goes through")
  }

  /// A mount that never answers ends with a time-out and frees its address;
  /// a second click while it hangs is told apart (and not reported).
  func testAMountThatNeverAnswersTimesOutAndFreesTheAddress() async throws {
    let key = "smb://nas.local/hung-\(UUID().uuidString)"
    var first: Result<[URL], NetworkMountService.MountError>?
    var cancelled = false
    NetworkMountService.attempt(
      key: key, timeout: .milliseconds(150), completion: { first = $0 },
      start: { _ in { cancelled = true } })
    var second: Result<[URL], NetworkMountService.MountError>?
    NetworkMountService.attempt(
      key: key, timeout: .seconds(5), completion: { second = $0 }, start: { _ in nil })
    let refused = await waitUntil { second != nil }
    XCTAssertTrue(refused)
    XCTAssertEqual(second, .failure(.alreadyConnecting))
    XCTAssertFalse(NetworkMountService.MountError.alreadyConnecting.isReportable)
    let timedOut = await waitUntil { first != nil }
    XCTAssertTrue(timedOut)
    XCTAssertEqual(first, .failure(.timedOut))
    XCTAssertTrue(cancelled, "the hung request is cancelled")

    var third: Result<[URL], NetworkMountService.MountError>?
    NetworkMountService.attempt(
      key: key, timeout: .seconds(5), completion: { third = $0 },
      start: { finish in
        finish(.success([]))
        return nil
      })
    let freed = await waitUntil { third != nil }
    XCTAssertTrue(freed)
    XCTAssertEqual(third, .success([]), "the address is free again")
  }
}

/// A Keychain that refuses every write.
private struct RefusingCredentialStore: CredentialStore {
  func secret(for serverID: UUID) throws -> String? { nil }
  func setSecret(_ secret: String, for serverID: UUID, label: CredentialLabel) throws {
    throw CredentialError.keychain(-25299)
  }
  func relabel(_ serverID: UUID, label: CredentialLabel) throws {}
  func removeSecret(for serverID: UUID) throws {}
}

/// A Bool any thread may read and write.
final class LockedFlag: @unchecked Sendable {
  private let lock = NSLock()
  // Guarded by `lock`.
  private var stored: Bool
  init(_ value: Bool) { stored = value }
  var value: Bool {
    get {
      lock.lock()
      defer { lock.unlock() }
      return stored
    }
    set {
      lock.lock()
      stored = newValue
      lock.unlock()
    }
  }
}
