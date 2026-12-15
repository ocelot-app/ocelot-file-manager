import AppKit
import SwiftUI

/// A checkbox that can show "some of the selected items": SwiftUI's Toggle
/// has no mixed state, NSButton has. A click always decides for all items
/// (mixed or off → on, on → off); the model's answer sets the final state.
struct MixedStateCheckbox: NSViewRepresentable {
  /// Identifies these controls among the panel's other checkboxes (tags are SwiftUI toggles).
  static let identifier = NSUserInterfaceItemIdentifier("ocelot.permissions.checkbox")

  var title = ""
  let state: TriState
  var isEnabled = true
  /// The value is not on disk yet (Properties apply on Apply): the title takes the accent colour.
  var isPending = false
  let onToggle: (Bool) -> Void

  func makeNSView(context: Context) -> NSButton {
    let button = NSButton(
      checkboxWithTitle: title, target: context.coordinator, action: #selector(Coordinator.clicked))
    button.allowsMixedState = true
    button.identifier = Self.identifier
    button.setContentHuggingPriority(.required, for: .horizontal)
    return button
  }

  func updateNSView(_ button: NSButton, context: Context) {
    if isPending, !title.isEmpty {
      button.attributedTitle = NSAttributedString(
        string: title,
        attributes: [
          .foregroundColor: NSColor.controlAccentColor,
          .font: button.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize),
        ])
    } else {
      button.title = title
    }
    button.state = Self.control(state)
    button.isEnabled = isEnabled
    context.coordinator.state = state
    context.coordinator.onToggle = onToggle
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  static func control(_ state: TriState) -> NSControl.StateValue {
    switch state {
    case .on: return .on
    case .off: return .off
    case .mixed: return .mixed
    }
  }

  final class Coordinator: NSObject {
    var state: TriState = .off
    var onToggle: (Bool) -> Void = { _ in }

    @objc func clicked(_ sender: NSButton) {
      let turnOn = state != .on
      // the model decides; the view follows its answer
      sender.state = MixedStateCheckbox.control(state)
      onToggle(turnOn)
    }
  }
}
