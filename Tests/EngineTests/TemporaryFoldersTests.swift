import CommonCrypto
import XCTest

/// Names of Ocelot's temporary folders.
final class TemporaryFoldersTests: XCTestCase {
  private func plainSHA256Half(_ text: String) -> String {
    let bytes = Array(text.utf8)
    var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
    CC_SHA256(bytes, CC_LONG(bytes.count), &digest)
    return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
  }

  func testANameIsShortStableAndHex() {
    let name = TemporaryFolders.hashName("/Volumes/Data/archive.zip")
    XCTAssertEqual(name.count, 32)
    XCTAssertTrue(name.allSatisfy(\.isHexDigit))
    XCTAssertEqual(name, TemporaryFolders.hashName("/Volumes/Data/archive.zip"))
    XCTAssertNotEqual(name, TemporaryFolders.hashName("/Volumes/Data/archive2.zip"))
  }

  func testANameIsNotThePlainHashOfItsKey() {
    let key = "https://example.com/a.txt"
    XCTAssertNotEqual(TemporaryFolders.hashName(key), plainSHA256Half(key))
    XCTAssertEqual(
      TemporaryFolders.hashName(key), plainSHA256Half(TemporaryFolders.hashDomain + key))
  }
}
