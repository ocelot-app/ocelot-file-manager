import XCTest

/// Folding sidebar sections: Tags starts folded, the choice is one setting.
final class SidebarSectionsTests: XCTestCase {
  /// A share mounted from a computer Network lists is shown by that
  /// computer's row (one row, one ⏏); a share mounted by
  /// address, or a local disk, belongs to no computer.
  func testASharesComputerIsTheNameItWasMountedUnder() throws {
    func share(_ server: String?, network: Bool = true) -> StandardLocations.Volume {
      var volume = StandardLocations.Volume(
        url: URL(fileURLWithPath: "/Volumes/member"), name: "member",
        isInternal: false, isNetwork: network, isRootFileSystem: false, totalCapacity: nil,
        availableCapacity: nil)
      volume.serverURL = server.flatMap { URL(string: $0) }
      return volume
    }
    XCTAssertEqual(
      SidebarModel.computerName(
        ofShare: share("smb://member@MacBook%20Pro%20%E2%80%94%20Studio._smb._tcp.local/member")),
      "MacBook Pro — Studio")
    XCTAssertNil(SidebarModel.computerName(ofShare: share("smb://192.168.1.20/member")))
    XCTAssertNil(SidebarModel.computerName(ofShare: share(nil)))
    XCTAssertNil(
      SidebarModel.computerName(
        ofShare: share("smb://Studio._smb._tcp.local/x", network: false)))
  }

  /// A computer whose shares are mounted keeps its row while the network
  /// browser has lost it (after sleep it starts over): its shares never
  /// flicker out as rows of their own; a share mounted by address does.
  func testAComputerWithMountedSharesKeepsItsRowWhenTheBrowserLosesIt() throws {
    func share(_ server: String) -> StandardLocations.Volume {
      var volume = StandardLocations.Volume(
        url: URL(fileURLWithPath: "/Volumes/x"), name: "x", isInternal: false,
        isNetwork: true, isRootFileSystem: false, totalCapacity: nil, availableCapacity: nil)
      volume.serverURL = URL(string: server)
      return volume
    }
    let mac = share("smb://a@MacBook%20Pro._smb._tcp.local/member")
    let byAddress = share("smb://192.168.1.20/Video")
    let lost = SidebarModel.computers(announced: [], mountedFrom: [mac, byAddress, mac])
    XCTAssertEqual(lost.map(\.name), ["MacBook Pro"], "one row, kept; none for an address")
    let announced = BonjourBrowser.Server(
      name: "MacBook Pro", serviceType: "_smb._tcp", scheme: "smb")
    let found = SidebarModel.computers(announced: [announced], mountedFrom: [mac])
    XCTAssertEqual(found, [announced], "no second row once the browser finds it again")
  }

  func testFoldingIsRememberedPerSection() {
    var setting = SidebarSections.defaultCollapsed
    XCTAssertEqual(SidebarSections.collapsed(in: setting), [.tags], "Tags starts folded")
    setting = SidebarSections.setting(.tags, open: true, in: setting)
    XCTAssertTrue(SidebarSections.collapsed(in: setting).isEmpty)
    setting = SidebarSections.setting(.network, open: false, in: setting)
    setting = SidebarSections.setting(.favorites, open: false, in: setting)
    XCTAssertEqual(setting, "favorites,network")
    XCTAssertEqual(
      SidebarSections.collapsed(in: "network,unknown,,tags"), [.network, .tags],
      "unknown names are ignored")
  }
}
