import AppKit
import SwiftUI
import XCTest

/// The "⋯" rendered for real in a dark sidebar list: a symbol painted
/// black leaves nothing brighter than the background.
@MainActor
final class SidebarMenuButtonTests: XCTestCase {
  /// Well above a dark sidebar (about 0.1), below the secondary grey of the symbol.
  private let visibleBrightness: CGFloat = 0.3

  func testSymbolIsVisibleInADarkSidebar() throws {
    let list = List {
      SidebarMenuButton { Button("Item") {} }
    }
    .listStyle(.sidebar)
    let hosting = NSHostingView(rootView: list)
    let window = hostOffScreen(hosting, size: NSSize(width: 120, height: 60))
    defer { window.close() }
    window.appearance = NSAppearance(named: .darkAqua)
    window.backgroundColor = .windowBackgroundColor
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))

    XCTAssertGreaterThan(try brightestPixel(of: hosting), visibleBrightness)
  }

  private func brightestPixel(of view: NSView) throws -> CGFloat {
    let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    var brightest: CGFloat = 0
    for x in 0..<bitmap.pixelsWide {
      for y in 0..<bitmap.pixelsHigh {
        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
        brightest = max(brightest, color.brightnessComponent * color.alphaComponent)
      }
    }
    return brightest
  }
}
