import XCTest

/// Which nearby Macs offer Share Screen, and where ⌘K sends a
/// `vnc://` address.
@MainActor
final class ScreenSharingRoutingTests: XCTestCase {
  private typealias Server = BonjourBrowser.Server

  private func announced(_ name: String, _ scheme: String) -> Server {
    let types = [
      "smb": "_smb._tcp", "afp": "_afpovertcp._tcp", "nfs": "_nfs._tcp", "vnc": "_rfb._tcp",
    ]
    return Server(name: name, serviceType: types[scheme] ?? "", scheme: scheme)
  }

  func testOneRowPerMacMarkedWhenItSharesItsScreen() {
    let rows = BonjourBrowser.merge([
      announced("Studio", "vnc"), announced("Studio", "afp"), announced("Studio", "smb"),
      announced("NAS", "smb"),
      announced("Mini", "vnc"),
    ])
    XCTAssertEqual(rows.map(\.name), ["Mini", "NAS", "Studio"])
    let studio = rows[2]
    XCTAssertEqual(studio.scheme, "smb", "the preferred file service")
    XCTAssertTrue(studio.sharesScreen)
    XCTAssertEqual(studio.url?.absoluteString, "smb://Studio._smb._tcp.local/")
    XCTAssertFalse(rows[1].sharesScreen, "a file server without _rfb._tcp offers no Share Screen")
    XCTAssertTrue(rows[0].isScreenOnly)
    XCTAssertTrue(rows[0].sharesScreen)
    XCTAssertNil(rows[0].url, "nothing to mount")
  }

  /// Bonjour names are free text: every one that can be an address comes
  /// back unchanged from the URL Ocelot mounts; one with "/" cannot be a host.
  func testServerNamesRoundTripThroughTheirMountAddress() throws {
    let names = [
      "Lab’s Mac", "Studio\u{00A0}Mac", "mac.mini.office", "Офис", "émile & co",
      String(repeating: "m", count: 63),
    ]
    for name in names {
      let server = BonjourBrowser.Server(name: name, serviceType: "_smb._tcp", scheme: "smb")
      let url = try XCTUnwrap(server.url, name)
      XCTAssertEqual(ScreenSharing.bonjourName(inServerURL: url), name, url.absoluteString)
    }
    let slash = BonjourBrowser.Server(name: "a/b", serviceType: "_smb._tcp", scheme: "smb")
    XCTAssertNil(slash.url, "a name with a slash is no host")
  }

  /// The screen's host comes from the screen-sharing service, else from the
  /// file service of the same Mac (the system may refuse the first type).
  func testTheScreenHostFallsBackToTheFileService() async {
    var asked: [String] = []
    let host = await ScreenSharingService.host(ofScreen: "Studio") { name, type in
      asked.append(type)
      return type == "_smb._tcp" ? "Studio.local." : nil
    }
    XCTAssertEqual(host, "Studio.local.")
    XCTAssertEqual(asked, ["_rfb._tcp", "_smb._tcp"])
    let none = await ScreenSharingService.host(ofScreen: "Gone") { _, _ in nil }
    XCTAssertNil(none)
  }

  func testConnectToServerSendsVNCToScreenSharingNeverToAMount() throws {
    let vnc = try XCTUnwrap(URL(string: "vnc://studio.local"))
    XCTAssertEqual(NetworkMountService.route(fromTyped: " vnc://studio.local "), .shareScreen(vnc))
    XCTAssertEqual(
      NetworkMountService.route(fromTyped: "nas.local/Public"),
      .mount(try XCTUnwrap(URL(string: "smb://nas.local/Public"))))
    XCTAssertNil(NetworkMountService.route(fromTyped: "vnc://"), "no host")
    XCTAssertNil(NetworkMountService.route(fromTyped: "ssh://host"))
  }

  func testMountRefusesAScreenSharingAddress() async throws {
    let url = try XCTUnwrap(URL(string: "vnc://studio.local"))
    let result = await NetworkMountService.mount(url, signIn: .automatic)
    guard case .failure(.invalidAddress) = result else {
      return XCTFail("vnc:// must never reach NetFS: \(result)")
    }
  }
}
