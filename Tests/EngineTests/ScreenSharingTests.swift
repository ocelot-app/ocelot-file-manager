import XCTest

/// The addresses handed to the system's Screen Sharing.
final class ScreenSharingTests: XCTestCase {
  func testHostNamesBecomeVNCAddresses() throws {
    XCTAssertEqual(
      ScreenSharing.url(host: "Studio.local.")?.absoluteString, "vnc://Studio.local",
      "the root dot goes")
    XCTAssertEqual(
      ScreenSharing.url(host: "Labs-MacBook-Pro.local")?.absoluteString,
      "vnc://Labs-MacBook-Pro.local")
    XCTAssertEqual(
      ScreenSharing.url(host: "Mac mini.local")?.absoluteString, "vnc://Mac%20mini.local",
      "never an invalid URL")
    let unicode = try XCTUnwrap(ScreenSharing.url(host: "Мак.local"))
    XCTAssertEqual(unicode.host(percentEncoded: false), "Мак.local")
    XCTAssertNil(ScreenSharing.url(host: ""))
    XCTAssertNil(ScreenSharing.url(host: "."))
  }

  func testOnlyVNCAddressesAreScreenSharing() throws {
    XCTAssertTrue(ScreenSharing.isScreenSharing(try XCTUnwrap(URL(string: "VNC://host"))))
    XCTAssertFalse(ScreenSharing.isScreenSharing(try XCTUnwrap(URL(string: "smb://host/share"))))
  }

  func testBonjourNameInsideAShareAddress() throws {
    func name(_ text: String) throws -> String? {
      ScreenSharing.bonjourName(inServerURL: try XCTUnwrap(URL(string: text)))
    }
    XCTAssertEqual(try name("smb://me@Studio._smb._tcp.local/Public"), "Studio")
    XCTAssertEqual(
      try name("smb://Lab%E2%80%99s%20Mac._smb._tcp.local./Public"), "Lab’s Mac",
      "spaces, apostrophes, the root dot")
    XCTAssertEqual(try name("afp://Old%20Mac._afpovertcp._tcp.local/Data"), "Old Mac")
    XCTAssertEqual(
      try name("nfs://Box._NFS._tcp.local/export"), "Box", "service types are case-insensitive")
    XCTAssertNil(try name("smb://studio.local/Public"), "a host name is not a Bonjour name")
    XCTAssertNil(try name("smb://192.168.1.5/Public"))
    XCTAssertNil(try name("smb://._smb._tcp.local/Public"), "an empty name")
  }
}
