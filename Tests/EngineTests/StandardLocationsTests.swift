import XCTest

final class StandardLocationsTests: XCTestCase {
  func testParentStopsAtRoot() {
    let deep = URL(fileURLWithPath: "/Users/someone/Documents", isDirectory: true)
    XCTAssertEqual(StandardLocations.parent(of: deep)?.path, "/Users/someone")
    XCTAssertEqual(
      StandardLocations.parent(of: URL(fileURLWithPath: "/Users", isDirectory: true))?.path, "/")
    XCTAssertNil(StandardLocations.parent(of: URL(fileURLWithPath: "/", isDirectory: true)))
  }

  /// Local disks, external ones included, read their capacity again; a
  /// network share keeps its numbers (a dead server would block the read).
  func testCapacityIsReadAgainForLocalVolumesOnly() {
    func volume(network: Bool) -> StandardLocations.Volume {
      StandardLocations.Volume(
        url: FileManager.default.temporaryDirectory, name: "disk", isInternal: false,
        isNetwork: network, isRootFileSystem: false, totalCapacity: nil, availableCapacity: nil)
    }
    let local = volume(network: false).withCurrentCapacity()
    XCTAssertNotNil(local.totalCapacity)
    XCTAssertNotNil(local.availableCapacity)
    XCTAssertEqual(local.name, "disk")
    let share = volume(network: true).withCurrentCapacity()
    XCTAssertNil(share.totalCapacity, "never asked")
    XCTAssertNil(share.availableCapacity)
    XCTAssertEqual(volume(network: true).withCapacity(of: local).totalCapacity, local.totalCapacity)
  }

  func testEveryVolumeButTheStartupDiskCanBeEjected() {
    func volume(_ path: String, root: Bool = false, network: Bool = false)
      -> StandardLocations.Volume
    {
      StandardLocations.Volume(
        url: URL(fileURLWithPath: path), name: "V", isInternal: false,
        isNetwork: network, isRootFileSystem: root, totalCapacity: nil, availableCapacity: nil)
    }
    XCTAssertFalse(volume("/", root: true).canEject)
    XCTAssertFalse(volume("/").canEject, "the root path even without the flag")
    XCTAssertTrue(
      volume("/Volumes/Backup SSD").canEject,
      "a USB or Thunderbolt disk macOS does not call ejectable")
    XCTAssertTrue(volume("/Volumes/Share", network: true).canEject)
    let startup = StandardLocations.mountedVolumes().first { $0.url.path == "/" }
    XCTAssertEqual(startup?.canEject, false, "the real startup disk is never offered")
  }

  func testVolumesInsideAnotherUsersHomeAreHidden() {
    let home = "/Users/me"
    XCTAssertTrue(
      StandardLocations.isInsideAnotherUsersHome("/Users/other/VMShare", currentHome: home))
    XCTAssertFalse(
      StandardLocations.isInsideAnotherUsersHome("/Users/me/VMShare", currentHome: home),
      "my own mount stays")
    XCTAssertTrue(
      StandardLocations.isInsideAnotherUsersHome("/Users/meow/x", currentHome: home),
      "'meow' is not 'me'")
    XCTAssertFalse(
      StandardLocations.isInsideAnotherUsersHome("/Users/Shared/disk", currentHome: home),
      "Shared is everyone's")
    XCTAssertFalse(StandardLocations.isInsideAnotherUsersHome("/Volumes/USB", currentHome: home))
    XCTAssertFalse(StandardLocations.isInsideAnotherUsersHome("/", currentHome: home))
    XCTAssertFalse(StandardLocations.isInsideAnotherUsersHome("/Users", currentHome: home))
    XCTAssertTrue(
      StandardLocations.mountedVolumes().allSatisfy {
        !StandardLocations.isInsideAnotherUsersHome(
          $0.url.path, currentHome: StandardLocations.home.path)
      })
  }

  func testNearestExistingAncestorIsPure() {
    let deep = URL(fileURLWithPath: "/a/b/c/d", isDirectory: true)
    let existing: Set<String> = ["/", "/a", "/a/b"]
    let found = StandardLocations.nearestExistingAncestor(of: deep) { existing.contains($0.path) }
    XCTAssertEqual(found.path, "/a/b")
    XCTAssertEqual(StandardLocations.nearestExistingAncestor(of: deep) { _ in false }.path, "/")
    XCTAssertEqual(
      StandardLocations.nearestExistingAncestor(of: deep) { _ in true }.path, "/a/b/c/d")
  }

  func testTheBootVolumeIsListedFirstWithAName() {
    let volumes = StandardLocations.mountedVolumes()
    XCTAssertEqual(volumes.first?.url.path, "/", "boot volume first")
    XCTAssertFalse(volumes.first?.name.isEmpty ?? true)
  }
}
