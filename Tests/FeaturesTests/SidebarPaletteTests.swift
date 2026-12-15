import AppKit
import SwiftUI
import XCTest

@MainActor
final class SidebarPaletteTests: XCTestCase {
  /// Places that follow the style; the star, the Trash and nearby devices keep fixed colours.
  private let places = SidebarTint.allCases.filter { ![.favorites, .bin, .nearby].contains($0) }

  func testUnknownOrMissingSettingFallsBackToColoured() {
    XCTAssertEqual(SidebarPalette.style(from: ""), .colored)
    XCTAssertEqual(SidebarPalette.style(from: "rainbow"), .colored)
    XCTAssertEqual(SidebarPalette.style(from: "monochrome"), .monochrome)
  }

  func testColouredGivesPlacesTheirOwnTones() {
    for tint in places where tint != .cloud {
      let color = SidebarPalette.color(for: tint, style: .colored)
      XCTAssertNotEqual(color, .secondary, "\(tint)")
      XCTAssertNotEqual(color, .accentColor, "\(tint)")
    }
  }

  func testTheCloudIsNeverGivenAToneOfOurOwn() {
    XCTAssertEqual(SidebarPalette.color(for: .cloud, style: .colored), .accentColor)
    XCTAssertEqual(SidebarPalette.color(for: .cloud, style: .accent), .accentColor)
    XCTAssertEqual(SidebarPalette.color(for: .cloud, style: .monochrome), .secondary)
  }

  func testAccentAndMonochromeUseOneColourForEveryPlace() {
    for tint in places {
      XCTAssertEqual(SidebarPalette.color(for: tint, style: .accent), .accentColor, "\(tint)")
      XCTAssertEqual(SidebarPalette.color(for: tint, style: .monochrome), .secondary, "\(tint)")
    }
  }

  func testStarKeepsItsColourAndNearbyStaysGreyInEveryStyle() {
    let star = SidebarPalette.color(for: .favorites, style: .colored)
    for style in SidebarPalette.Style.allCases {
      XCTAssertEqual(SidebarPalette.color(for: .favorites, style: style), star, "\(style)")
      XCTAssertEqual(SidebarPalette.color(for: .nearby, style: style), .secondary, "\(style)")
    }
  }

  func testTheTrashIsRedInEveryStyle() throws {
    let bin = SidebarPalette.color(for: .bin, style: .colored)
    for style in SidebarPalette.Style.allCases {
      XCTAssertEqual(SidebarPalette.color(for: .bin, style: style), bin, "\(style)")
    }
    for appearance in [NSAppearance.Name.aqua, .darkAqua] {
      var rgb: (red: CGFloat, green: CGFloat, blue: CGFloat) = (0, 0, 0)
      NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
        if let color = NSColor(bin).usingColorSpace(.sRGB) {
          rgb = (color.redComponent, color.greenComponent, color.blueComponent)
        }
      }
      XCTAssertGreaterThan(rgb.red, rgb.green + 0.25, "\(appearance.rawValue): red, not grey")
      XCTAssertGreaterThan(rgb.red, rgb.blue + 0.25, "\(appearance.rawValue)")
    }
  }

  func testEverySidebarItemMapsToAPlaceTint() {
    for item in SidebarItem.allCases {
      XCTAssertNotEqual(SidebarTint(item), .nearby, "\(item)")
    }
    XCTAssertEqual(SidebarTint(.favorites), .favorites)
    XCTAssertEqual(SidebarTint(.externalDisks), .disk)
  }

  func testFolderColourIsTheMeanOfOpaquePixels() throws {
    let image = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
      NSColor(srgbRed: 0.2, green: 0.6, blue: 0.9, alpha: 1).setFill()
      rect.fill()
      return true
    }
    let color = try XCTUnwrap(FolderIconColor.average(of: image)?.usingColorSpace(.sRGB))
    XCTAssertEqual(color.redComponent, 0.2, accuracy: 0.02)
    XCTAssertEqual(color.greenComponent, 0.6, accuracy: 0.02)
    XCTAssertEqual(color.blueComponent, 0.9, accuracy: 0.02)
  }

  func testTransparentImageHasNoFolderColour() {
    XCTAssertNil(FolderIconColor.average(of: NSImage(size: NSSize(width: 32, height: 32))))
  }
}
