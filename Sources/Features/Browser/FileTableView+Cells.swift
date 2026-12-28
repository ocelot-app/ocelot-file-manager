import AppKit
import SwiftUI

/// Name cell with icon + text + tag dots + optional plugin badge on the icon.
final class NameCellView: NSTableCellView {
  let dots = TagDotsNSView()
  private var badgeView: NSImageView?

  /// The name, or for a name with a character that reverses the text after
  /// it, the letters in their real order with that character as a marker
  /// chip, a warning sign, and the reason in the tooltip (NameDirection).
  func showName(_ name: String, fontSize: CGFloat) {
    guard let text = textField else { return }
    guard NameDirection.hasOverride(name) else {
      text.stringValue = NameDirection.plain(name)
      text.toolTip = nil
      return
    }
    text.attributedStringValue = Self.markedName(name, fontSize: fontSize)
    text.toolTip = String(
      localized:
        "This name contains an invisible character that reverses the letters after it on screen. The real name is shown, with the character marked."
    )
  }

  static func markedName(_ name: String, fontSize: CGFloat) -> NSAttributedString {
    let result = NSMutableAttributedString()
    let font = NSFont.systemFont(ofSize: fontSize)
    let markerFont = NSFont.systemFont(ofSize: max(fontSize - 3, 8), weight: .semibold)
    for part in NameDirection.parts(of: name) {
      switch part {
      case .text(let text):
        result.append(NSAttributedString(string: text, attributes: [.font: font]))
      case .marker(let label):
        result.append(
          NSAttributedString(
            string: " \(label) ",
            attributes: [
              .font: markerFont, .foregroundColor: NSColor.systemOrange,
              .backgroundColor: NSColor.systemOrange.withAlphaComponent(0.18),
            ]))
      }
    }
    if let warning = NSImage(
      systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
    {
      let attachment = NSTextAttachment()
      attachment.image = warning.withSymbolConfiguration(
        .init(pointSize: fontSize - 1, weight: .regular).applying(
          .init(paletteColors: [.systemOrange])))
      result.append(NSAttributedString(string: " "))
      result.append(NSAttributedString(attachment: attachment))
    }
    return result
  }

  func setBadge(_ badge: (symbol: String, color: String)?) {
    guard let badge, let icon = imageView else {
      badgeView?.isHidden = true
      return
    }
    let view = badgeView ?? makeBadgeView(over: icon)
    view.image = NSImage(systemSymbolName: badge.symbol, accessibilityDescription: nil)
    view.contentTintColor = NSColor(TagColors.color(for: badge.color))
    view.isHidden = false
  }

  private func makeBadgeView(over icon: NSImageView) -> NSImageView {
    let view = NSImageView()
    view.translatesAutoresizingMaskIntoConstraints = false
    view.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .bold)
    addSubview(view)
    NSLayoutConstraint.activate([
      view.trailingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 3),
      view.bottomAnchor.constraint(equalTo: icon.bottomAnchor, constant: 3),
      view.widthAnchor.constraint(equalToConstant: 10),
      view.heightAnchor.constraint(equalToConstant: 10),
    ])
    badgeView = view
    return view
  }
}

/// Tiny custom-drawn tag dots (no per-row hosting views), overlapping so
/// several fit in a narrow cell.
final class TagDotsNSView: NSView {
  var tags: [String] = [] { didSet { if tags != oldValue { needsDisplay = true } } }
  /// More dots than this stop being readable.
  static let maxDots = 4
  private static let diameter: CGFloat = 9
  /// Each next dot starts this far right of the previous one (they overlap).
  private static let step: CGFloat = 6

  override func draw(_ dirtyRect: NSRect) {
    var x: CGFloat = 0
    for tag in tags.prefix(Self.maxDots) {
      let color = NSColor(TagColors.color(for: tag))
      let rect = NSRect(
        x: x, y: (bounds.height - Self.diameter) / 2, width: Self.diameter, height: Self.diameter)
      color.setFill()
      NSBezierPath(ovalIn: rect).fill()
      NSColor.windowBackgroundColor.setStroke()
      NSBezierPath(ovalIn: rect).stroke()
      x += Self.step
    }
  }
}

/// Subclass only to route key events and the context menu to the coordinator.
final class FileNSTableView: NSTableView {
  weak var coordinatorHandle: FileTableView.Coordinator?

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { coordinatorHandle?.takeKeyboard() }
  }

  override func mouseDown(with event: NSEvent) {
    coordinatorHandle?.mouseDown(event)  // before super: it needs the selection as it was
    super.mouseDown(with: event)
  }

  override func keyDown(with event: NSEvent) {
    if coordinatorHandle?.handleKey(event) == true { return }
    super.keyDown(with: event)
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    coordinatorHandle?.menu(for: event) ?? super.menu(for: event)
  }
}

/// Spacing inside the list's cells, in points.
private enum CellLayout {
  /// Between a cell's edge and its content.
  static let inset: CGFloat = 4
  /// Between the icon, the name and the tag dots.
  static let gap: CGFloat = 6
  /// Room for `TagDotsNSView.maxDots` overlapping tag dots.
  static let tagDotsWidth: CGFloat = 34
  static let tagDotsHeight: CGFloat = 10
  /// A plugin column's symbol: small enough to sit beside text on any row size.
  static let pluginSymbolSide: CGFloat = 14
  static let pluginSymbolPoints: CGFloat = 12
}

/// Making the list's cells; `tableView(_:viewFor:row:)` fills them.
extension FileTableView.Coordinator {
  func dequeue(_ tableView: NSTableView, _ columnID: NSUserInterfaceItemIdentifier)
    -> NSTableCellView
  {
    // Identifier carries the list size so cells laid out for another size are never reused.
    let id = NSUserInterfaceItemIdentifier(columnID.rawValue + "@" + listSize.rawValue)
    if let reused = tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView {
      return reused
    }
    if columnID.rawValue.hasPrefix(PaneModel.pluginColumnPrefix) { return makePluginCell(id) }
    let text = NSTextField(labelWithString: "")
    text.lineBreakMode = .byTruncatingMiddle
    text.translatesAutoresizingMaskIntoConstraints = false
    text.isEditable = false
    text.isSelectable = false
    text.delegate = self
    text.font = .systemFont(ofSize: NSFont.systemFontSize)
    let cell: NSTableCellView
    if columnID == Self.nameColumnID {
      cell = makeNameCell(text: text)
    } else {
      cell = makeTextCell(text: text)
      // A size that does not fit loses its head ("…4,59 GB"), never its middle.
      if columnID == Self.sizeColumnID { text.lineBreakMode = .byTruncatingHead }
    }
    cell.identifier = id
    return cell
  }

  /// Icon, name and tag dots; the name gives way first when the column narrows.
  private func makeNameCell(text: NSTextField) -> NameCellView {
    let cell = NameCellView()
    let icon = listSize.iconSize
    let image = NSImageView()
    image.translatesAutoresizingMaskIntoConstraints = false
    let dots = cell.dots
    dots.translatesAutoresizingMaskIntoConstraints = false
    for view in [text, image, dots] { cell.addSubview(view) }
    cell.textField = text
    cell.imageView = image
    NSLayoutConstraint.activate([
      image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: CellLayout.inset),
      image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
      image.widthAnchor.constraint(equalToConstant: icon),
      image.heightAnchor.constraint(equalToConstant: icon),
      text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: CellLayout.gap),
      text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
      dots.leadingAnchor.constraint(equalTo: text.trailingAnchor, constant: CellLayout.gap),
      dots.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
      dots.trailingAnchor.constraint(
        lessThanOrEqualTo: cell.trailingAnchor, constant: -CellLayout.inset),
      dots.widthAnchor.constraint(equalToConstant: CellLayout.tagDotsWidth),
      dots.heightAnchor.constraint(equalToConstant: CellLayout.tagDotsHeight),
    ])
    text.setContentHuggingPriority(.defaultLow, for: .horizontal)
    text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return cell
  }

  private func makeTextCell(text: NSTextField) -> NSTableCellView {
    let cell = NSTableCellView()
    cell.addSubview(text)
    cell.textField = text
    NSLayoutConstraint.activate([
      text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: CellLayout.inset),
      text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -CellLayout.inset),
      text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
    ])
    return cell
  }

  /// Plugin cell: a small symbol image + text, either may be empty.
  private func makePluginCell(_ id: NSUserInterfaceItemIdentifier) -> NSTableCellView {
    let cell = NSTableCellView()
    cell.identifier = id
    let image = NSImageView()
    image.translatesAutoresizingMaskIntoConstraints = false
    image.symbolConfiguration = NSImage.SymbolConfiguration(
      pointSize: CellLayout.pluginSymbolPoints, weight: .regular)
    cell.addSubview(image)
    cell.imageView = image
    let text = NSTextField(labelWithString: "")
    text.translatesAutoresizingMaskIntoConstraints = false
    text.lineBreakMode = .byTruncatingTail
    text.font = .systemFont(ofSize: NSFont.systemFontSize)
    cell.addSubview(text)
    cell.textField = text
    NSLayoutConstraint.activate([
      image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: CellLayout.inset),
      image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
      image.widthAnchor.constraint(equalToConstant: CellLayout.pluginSymbolSide),
      image.heightAnchor.constraint(equalToConstant: CellLayout.pluginSymbolSide),
      text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: CellLayout.inset),
      text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -CellLayout.inset),
      text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
    ])
    return cell
  }
}
