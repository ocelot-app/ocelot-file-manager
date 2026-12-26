import AppKit
import SwiftUI
import XCTest

/// The Properties panel rendered for a sidebar row while a decoy is selected
/// in the pane: what it reads and edits is the row's item.
@MainActor
final class TreePropertiesPanelTests: TreeCommandTestCase {
  private var window: NSWindow?
  private var state: WindowState!
  private let service = PermissionService()

  override func tearDown() async throws {
    window?.close()
    window = nil
    state?.retire()
    lchflags(folder.path, 0)
    try await super.tearDown()
  }

  private func hostPanel() async -> NSView {
    state = WindowState(startURL: shown) { [harness] url in harness!.makePane(at: url) }
    let pane = state.activePane
    await pane.reloadAndWait()
    pane.selection = [decoy.path]
    let registry = CommandRegistry()
    registry.registerBuiltins(undo: harness.undo, windowOpener: WindowOpener())
    let root = InfoPanelView(pane: pane).environment(registry).environment(ProExtensions())
      .defaultAppStorage(harness.settings)
      .frame(width: 320)
    let hosting = NSHostingView(rootView: root)
    hosting.sizingOptions = []
    window = hostOffScreen(hosting, size: NSSize(width: 320, height: 1_400))
    return hosting
  }

  private func find<Found: NSView>(_ type: Found.Type, in view: NSView) -> [Found] {
    (view as? Found).map { [$0] } ?? view.subviews.flatMap { find(type, in: $0) }
  }

  /// Hidden, Locked, Hide extension, in the panel's order.
  private func flags(in view: NSView) -> [NSButton] {
    find(NSButton.self, in: view).filter { $0.identifier == MixedStateCheckbox.identifier }
  }

  func testThePanelShowsTheRowsFlagsNotTheSelections() async throws {
    _ = try service.apply(.flag(.locked, on: true), to: folder)
    let panel = await hostPanel()
    await expect { self.flags(in: panel).map(\.state) == [.off, .off, .off] }
    state.showProperties(of: try subject(folder))
    await expect { self.flags(in: panel).dropFirst().first?.state == .on }
    state.propertiesFollowPane()
    await expect { self.flags(in: panel).map(\.state) == [.off, .off, .off] }
  }

  /// A change ticked for one row and not applied must not reach the next.
  func testAPendingChangeDoesNotMoveToTheNextRow() async throws {
    let other = try harness.dir("Other", in: place)
    let panel = await hostPanel()
    state.showProperties(of: try subject(folder))
    await expect { self.flags(in: panel).count == 3 }
    try await Task.sleep(for: .milliseconds(200))  // the decoy's controls give way to the row's
    flags(in: panel).first?.performClick(nil)
    await expect { self.flags(in: panel).first?.state == .on }

    for next in [try subject(other), nil] {
      if let next { state.showProperties(of: next) } else { state.propertiesFollowPane() }
      await expect { self.flags(in: panel).first?.state == .off }
    }
    for url in [folder!, other, decoy!] {
      XCTAssertFalse(try service.read(url).flags.contains(.hidden), url.lastPathComponent)
    }
  }
}
