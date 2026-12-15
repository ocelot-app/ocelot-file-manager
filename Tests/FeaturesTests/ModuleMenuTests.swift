import SwiftUI
import XCTest

@MainActor
/// Where a module (Pro) shows its commands outside the context menus:
/// File, View, Tools, the empty-area menu. The core lists nothing itself.
final class ModuleMenuTests: XCTestCase {
  private func registry(with ids: [CommandID]) -> CommandRegistry {
    let registry = CommandRegistry()
    for id in ids {
      registry.register(
        CommandDescriptor(
          id: id, title: id.rawValue, placement: .menuBar,
          availability: AvailabilityRule(minSelection: 0))
      ) { _, _ in }
    }
    return registry
  }

  func testAFreeShortcutIsKeptAndShown() {
    let tool = CommandID("test.tool")
    let registry = registry(with: [tool])
    registry.list(tool, in: .tools, shortcut: BuiltinShortcut("j", [.command, .option]))
    XCTAssertEqual(registry.moduleSections(.tools).flatMap(\.ids), [tool])
    XCTAssertEqual(registry.shortcut(for: tool)?.display, "⌥⌘J")
  }

  func testAShortcutABuiltinOrAnotherToolUsesIsDropped() {
    let first = CommandID("test.first")
    let second = CommandID("test.second")
    let third = CommandID("test.third")
    let registry = registry(with: [first, second, third])
    registry.list(first, in: .tools, shortcut: BuiltinShortcut("d"))  // ⌘D = Duplicate
    registry.list(second, in: .tools, shortcut: BuiltinShortcut("j", [.command, .option]))
    registry.list(third, in: .tools, shortcut: BuiltinShortcut("j", [.command, .option]))
    XCTAssertEqual(
      registry.moduleSections(.tools).flatMap(\.ids), [first, second, third],
      "every command stays in the menu")
    XCTAssertNil(registry.shortcut(for: first))
    XCTAssertNotNil(registry.shortcut(for: second))
    XCTAssertNil(registry.shortcut(for: third), "the first tool to ask keeps the key")
  }

  func testGroupsAreSeparatedInListingOrder() {
    let a = CommandID("test.a")
    let b = CommandID("test.b")
    let c = CommandID("test.c")
    let d = CommandID("test.d")
    let registry = registry(with: [a, b, c, d])
    registry.list(a, in: .tools, group: "one")
    registry.list(b, in: .tools, group: "two")
    registry.list(c, in: .tools, group: "two")
    registry.list(d, in: .tools)
    XCTAssertEqual(
      registry.moduleSections(.tools).map(\.ids), [[a], [b, c], [d]],
      "a divider between groups, none inside one")
  }

  func testAnUnregisteredOrRepeatedCommandIsNotListed() {
    let tool = CommandID("test.tool")
    let registry = registry(with: [tool])
    registry.list(CommandID("test.missing"), in: .tools)
    registry.list(tool, in: .tools)
    registry.list(tool, in: .tools)
    XCTAssertEqual(registry.moduleSections(.tools).flatMap(\.ids), [tool])
  }

  func testMenusAreSeparateAndAGroupMayOpenASubmenu() {
    let toggle = CommandID("test.toggle")
    let move = CommandID("test.move")
    let clear = CommandID("test.clear")
    let registry = registry(with: [toggle, move, clear])
    registry.list(toggle, in: .view, group: "strip")
    registry.list(move, in: .view, group: "strip.items", submenu: "Strip")
    registry.list(clear, in: .view, group: "strip.items", submenu: "Strip")
    registry.list(move, in: .background, group: "strip")
    XCTAssertEqual(
      registry.moduleSections(.view),
      [
        ModuleMenuSection(submenu: nil, ids: [toggle]),
        ModuleMenuSection(submenu: "Strip", ids: [move, clear]),
      ])
    XCTAssertEqual(registry.moduleSections(.background).map(\.ids), [[move]])
    XCTAssertTrue(registry.moduleSections(.file).isEmpty)
    XCTAssertTrue(registry.moduleSections(.tools).isEmpty, "no Tools menu without a tool")
  }

  func testACheckmarkFollowsThePaneAndIsOffWithoutOne() async throws {
    let harness = try PaneHarness()
    defer { harness.tearDown() }
    let toggle = CommandID("test.toggle")
    let plain = CommandID("test.plain")
    let registry = registry(with: [toggle, plain])
    var on = false
    registry.setCheckmark(toggle) { _ in on }
    let pane = await harness.pane()
    XCTAssertEqual(registry.isChecked(toggle, pane: pane), false)
    on = true
    XCTAssertEqual(registry.isChecked(toggle, pane: pane), true)
    XCTAssertEqual(registry.isChecked(toggle, pane: nil), false)
    XCTAssertNil(registry.isChecked(plain, pane: pane), "a plain command has no checkmark")
  }

  func testTheCoreAloneListsNothingAndHasNoModuleCommands() {
    let registry = CommandRegistry()
    registry.registerBuiltins(undo: AppUndo(), windowOpener: WindowOpener())
    for menu in [ModuleMenu.file, .view, .tools, .background] {
      XCTAssertTrue(registry.moduleSections(menu).isEmpty, "\(menu)")
    }
    // Pro features never register in the core: panel layouts, Compare, the
    // Shelf, Sync, Find Duplicates — every Pro id has one of these prefixes.
    let proPrefixes = [
      "ocelot.pro.", "ocelot.layout.", "ocelot.shelf.", "ocelot.view.compare", "ocelot.view.stop",
      "ocelot.view.toggleShelf",
    ]
    for id in registry.orderedIDs {
      XCTAssertFalse(proPrefixes.contains { id.rawValue.hasPrefix($0) }, id.rawValue)
    }
  }

  func testAModuleCannotTakeTheRedoAliasOrASystemKey() {
    let registry = CommandRegistry()
    for (key, why) in [("y", "⌘Y redoes"), ("q", "⌘Q quits"), ("h", "⌘H hides the app")] {
      let id = CommandID("test.tool.\(key)")
      registry.register(
        CommandDescriptor(
          id: id, title: "Tool", placement: .menuBar,
          availability: AvailabilityRule(minSelection: 0))
      ) { _, _ in }
      registry.list(id, in: .tools, shortcut: BuiltinShortcut(KeyEquivalent(Character(key))))
      XCTAssertNil(registry.shortcut(for: id), why)
    }
  }
}
