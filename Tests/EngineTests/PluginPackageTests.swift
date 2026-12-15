import XCTest

final class PluginPackageTests: XCTestCase {
  func testAPackageIsKnownByItsExtensionInAnyCase() throws {
    XCTAssertTrue(PluginPackage.isPackage(URL(fileURLWithPath: "/tmp/Words.ocelotplugin")))
    XCTAssertTrue(
      PluginPackage.isPackage(URL(fileURLWithPath: "/Volumes/USB/WORDS.OCELOTPLUGIN")),
      "FAT volumes and tools on other systems write capitals")
    XCTAssertFalse(PluginPackage.isPackage(URL(fileURLWithPath: "/tmp/Words.zip")))
    XCTAssertFalse(PluginPackage.isPackage(URL(fileURLWithPath: "/tmp/ocelotplugin")))
    XCTAssertFalse(
      PluginPackage.isPackage(try XCTUnwrap(URL(string: "https://example.com/Words.ocelotplugin"))),
      "only a file on this Mac is installed")
  }
}
