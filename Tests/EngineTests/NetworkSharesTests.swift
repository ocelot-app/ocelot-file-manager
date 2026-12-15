import XCTest

/// A file server's shares as a place: addresses, the share list the system
/// returns, the sign-ins kept per server, and readable status codes.
final class NetworkSharesTests: XCTestCase {
  func testAServerPlaceRoundTripsAndTitlesWithTheComputersName() throws {
    let host = "MacBook Pro — Studio._smb._tcp.local"
    let place = try XCTUnwrap(PlaceURL.url(for: .server(scheme: "smb", host: host)))
    XCTAssertEqual(PlaceURL.place(of: place), .server(scheme: "smb", host: host))
    XCTAssertEqual(Place.server(scheme: "smb", host: host).title, "MacBook Pro — Studio")
    XCTAssertEqual(NetworkServer.displayName(ofHost: "nas.local"), "nas.local")
    XCTAssertNil(
      PlaceURL.url(for: .server(scheme: "nfs", host: "x")), "NFS mounts, it lists nothing")
    XCTAssertNil(PlaceURL.url(for: .server(scheme: "smb", host: "a/b")))
    XCTAssertNil(PlaceURL.place(of: try XCTUnwrap(URL(string: "place:///server/smb/"))))
    XCTAssertNil(PlaceURL.place(of: try XCTUnwrap(URL(string: "place:///server/ftp/host"))))
  }

  /// A Mac's Bonjour name has spaces and "—": the address still forms, the
  /// same one the nearby browser hands to the system, and shares extend it.
  func testAServerAddressFormsForABonjourNameWithSpacesAndDashes() throws {
    let host = "MacBook Pro — Studio._smb._tcp.local"
    let server = try XCTUnwrap(NetworkServer.serverURL(scheme: "smb", host: host))
    XCTAssertEqual(
      server.absoluteString, "smb://MacBook%20Pro%20%E2%80%94%20Studio._smb._tcp.local/")
    XCTAssertEqual(server.host(percentEncoded: false), host)
    let share = try XCTUnwrap(NetworkServer.shareURL(server, share: "Папка «Общие» (Studio)"))
    XCTAssertEqual(share.host(percentEncoded: false), host)
    XCTAssertEqual(share.path(percentEncoded: false), "/Папка «Общие» (Studio)")
  }

  func testShareAddressesNeverCarryCredentials() throws {
    let server = try XCTUnwrap(URL(string: "smb://member:secret@nas.local/"))
    let share = try XCTUnwrap(NetworkServer.shareURL(server, share: "Photos 2024"))
    XCTAssertEqual(share.absoluteString, "smb://nas.local/Photos%202024")
  }

  /// Hidden and administrative shares, printers and unusable names stay out;
  /// a display name wins; mounted shares point at their mount point.
  func testTheShareListKeepsFoldersAPersonUses() throws {
    let listed: [String: [String: Any]] = [
      "Users": [:],
      "member": [NetworkShare.Keys.mountPath: "/Volumes/member"],
      "IPC$": [:],
      "C$": [NetworkShare.Keys.isHidden: false],
      "Secret": [NetworkShare.Keys.isHidden: true],
      "Printer": [NetworkShare.Keys.printer: true],
      "a/b": [:],
      "": [:],
      "raw": [NetworkShare.Keys.displayName: "Shared (Studio)"],
      "zz": [NetworkShare.Keys.displayName: "../Users"],
    ]
    let shares = NetworkShare.shares(from: listed)
    XCTAssertEqual(shares.map(\.displayName), ["member", "Shared (Studio)", "Users", "zz"])
    XCTAssertEqual(
      shares.map(\.name), ["member", "raw", "Users", "zz"],
      "the server's label never replaces the share's name; a label with '/' is ignored")
    XCTAssertEqual(shares.first?.mountPath, "/Volumes/member")

    let server = try XCTUnwrap(NetworkServer.serverURL(scheme: "smb", host: "nas.local"))
    let mounted = try XCTUnwrap(shares[0].item(onServer: server))
    XCTAssertTrue(mounted.url.isFileURL, "a mounted share is the folder on disk")
    XCTAssertEqual(mounted.url.path, "/Volumes/member")
    let unmounted = try XCTUnwrap(shares[2].item(onServer: server))
    XCTAssertEqual(unmounted.url.absoluteString, "smb://nas.local/Users")
    let labelled = try XCTUnwrap(shares[1].item(onServer: server))
    XCTAssertEqual(labelled.url.absoluteString, "smb://nas.local/raw", "the address is the name")
    XCTAssertEqual(labelled.name, "Shared (Studio)", "the row shows the label")
    XCTAssertTrue(unmounted.isDirectory)
  }

  func testAHostileShareListIsCapped() {
    var listed: [String: [String: Any]] = [:]
    for index in 0..<(NetworkShare.maxShares + 50) { listed["s\(index)"] = [:] }
    XCTAssertEqual(NetworkShare.shares(from: listed).count, NetworkShare.maxShares)
  }

  func testSignInsAreKeptPerServerRememberedOnlyWhenAskedAndForgotten() async throws {
    let keychain = InMemoryCredentialStore()
    let signIns = NetworkSignIns(credentials: keychain)
    XCTAssertEqual(signIns.signIn(scheme: "smb", host: "nas"), .automatic)

    signIns.set(.user(name: "member", password: "pw"), scheme: "smb", host: "NAS", remember: true)
    XCTAssertEqual(
      signIns.signIn(scheme: "SMB", host: "nas"), .user(name: "member", password: "pw"))
    let fresh = NetworkSignIns(credentials: keychain)
    // The Keychain write runs off the caller (it may prompt): wait for it.
    let remembered = await waitUntil {
      fresh.signIn(scheme: "smb", host: "nas") == .user(name: "member", password: "pw")
    }
    XCTAssertTrue(remembered, "remembered in the Keychain for the next run")
    let label = try XCTUnwrap(keychain.label(for: NetworkSignIns.id(for: "smb://nas")))
    XCTAssertEqual(label.kind, "SMB password")

    signIns.set(.guest, scheme: "smb", host: "other", remember: true)
    XCTAssertEqual(
      NetworkSignIns(credentials: keychain).signIn(scheme: "smb", host: "other"), .automatic,
      "guest access is not a secret to keep")

    signIns.set(.user(name: "b", password: "c"), scheme: "smb", host: "temp", remember: false)
    XCTAssertEqual(
      NetworkSignIns(credentials: keychain).signIn(scheme: "smb", host: "temp"), .automatic)

    fresh.forget(scheme: "smb", host: "nas")
    XCTAssertEqual(fresh.signIn(scheme: "smb", host: "nas"), .automatic)
    XCTAssertEqual(
      NetworkSignIns(credentials: keychain).signIn(scheme: "smb", host: "nas"), .automatic)
  }

  func testAStoredSecretThatIsNotASignInIsIgnored() {
    XCTAssertNil(NetworkSignIns.Stored.decode("not json"))
    XCTAssertNil(NetworkSignIns.Stored.decode(#"{"user":"","password":"x"}"#))
    XCTAssertEqual(
      NetworkSignIns.Stored.decode(#"{"user":"a","password":""}"#), .user(name: "a", password: ""))
  }

  func testStatusCodesReadAsSentencesAndACancelIsNoError() {
    XCTAssertTrue(NetworkStatus.isCancelled(-128))
    XCTAssertTrue(NetworkStatus.isCancelled(ECANCELED))
    XCTAssertFalse(NetworkStatus.isCancelled(EPIPE))
    XCTAssertTrue(NetworkStatus.isAuthentication(EAUTH))
    XCTAssertEqual(
      NetworkStatus.message(for: EPIPE), "The server closed the connection. Try again.")
    XCTAssertFalse(NetworkStatus.message(for: -128).contains("Unknown error"))
    XCTAssertTrue(NetworkStatus.message(for: 12_345).contains("12345"))
  }
}
