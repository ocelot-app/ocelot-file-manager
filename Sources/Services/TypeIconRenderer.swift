import AppKit

/// Draws the file-type icons: a page with a folded corner, the
/// category's glyph or the language's logo, and the extension on a coloured
/// band. One NSImage per look, drawn on demand at every size and in the
/// current appearance (light / dark) — no bitmap per row, no per-size cache.
@MainActor
enum TypeIconRenderer {
  private static var cache: [FileTypeInfo: NSImage] = [:]
  /// Nominal size; the drawing handler scales to whatever the view asks for.
  private static let canvas = NSSize(width: 64, height: 64)
  /// Where the logos are (FileIcons.xcassets): the app; tests point it at their own bundle.
  static var assetBundle = Bundle.main {
    didSet { cache.removeAll() }
  }

  static func icon(for info: FileTypeInfo) -> NSImage {
    if let cached = cache[info] { return cached }
    let glyph = glyphImage(for: info)
    let color = Self.color(for: info.category)
    let label = info.label
    let image = NSImage(size: canvas, flipped: false) { rect in
      draw(in: rect, glyph: glyph, color: color, label: label)
      return true
    }
    image.accessibilityDescription = label.isEmpty ? String(localized: "Document") : label
    cache[info] = image
    return image
  }

  /// The number of distinct looks drawn so far (tests: one per look).
  static var cachedCount: Int { cache.count }

  private static func glyphImage(for info: FileTypeInfo) -> NSImage? {
    if let logo = info.logo, let image = assetBundle.image(forResource: logo) { return image }
    return symbol(for: info.category).flatMap {
      NSImage(systemSymbolName: $0, accessibilityDescription: nil)
    }
  }

  // MARK: Drawing

  private static let pageFill = NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      ? NSColor(white: 0.24, alpha: 1) : .white
  }
  private static let pageStroke = NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      ? NSColor(white: 1, alpha: 0.25) : NSColor(white: 0, alpha: 0.2)
  }

  private static func draw(in rect: NSRect, glyph: NSImage?, color: NSColor, label: String) {
    let page = rect.insetBy(dx: rect.width * 0.16, dy: rect.height * 0.04)
    let fold = page.width * 0.28
    let outline = NSBezierPath()
    outline.move(to: NSPoint(x: page.minX, y: page.minY))
    outline.line(to: NSPoint(x: page.maxX, y: page.minY))
    outline.line(to: NSPoint(x: page.maxX, y: page.maxY - fold))
    outline.line(to: NSPoint(x: page.maxX - fold, y: page.maxY))
    outline.line(to: NSPoint(x: page.minX, y: page.maxY))
    outline.close()
    pageFill.setFill()
    outline.fill()
    pageStroke.setStroke()
    outline.lineWidth = max(1, rect.width / 64)
    outline.stroke()

    let corner = NSBezierPath()
    corner.move(to: NSPoint(x: page.maxX - fold, y: page.maxY))
    corner.line(to: NSPoint(x: page.maxX - fold, y: page.maxY - fold))
    corner.line(to: NSPoint(x: page.maxX, y: page.maxY - fold))
    pageStroke.setStroke()
    corner.lineWidth = outline.lineWidth
    corner.stroke()

    let band = NSRect(
      x: page.minX, y: page.minY + page.height * 0.08, width: page.width, height: page.height * 0.22
    )
    if !label.isEmpty { drawLabel(label, in: band, color: color) }
    let glyphTop = page.maxY - fold * 0.6
    let glyphBottom =
      label.isEmpty ? page.minY + page.height * 0.15 : band.maxY + page.height * 0.06
    let side = min(page.width * 0.62, glyphTop - glyphBottom)
    let glyphRect = NSRect(
      x: page.midX - side / 2, y: glyphBottom + (glyphTop - glyphBottom - side) / 2, width: side,
      height: side)
    if let glyph { drawGlyph(glyph, in: glyphRect, tint: color) }
  }

  private static func drawLabel(_ label: String, in band: NSRect, color: NSColor) {
    color.setFill()
    NSBezierPath(roundedRect: band, xRadius: band.height * 0.2, yRadius: band.height * 0.2).fill()
    let fontSize = band.height * (label.count > 3 ? 0.62 : 0.72)
    let attributes: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: fontSize, weight: .bold),
      .foregroundColor: NSColor.white,
    ]
    let text = NSAttributedString(string: label, attributes: attributes)
    let size = text.size()
    text.draw(at: NSPoint(x: band.midX - size.width / 2, y: band.midY - size.height / 2))
  }

  /// Logos keep their own colours; SF Symbols take the category colour.
  private static func drawGlyph(_ glyph: NSImage, in rect: NSRect, tint: NSColor) {
    guard glyph.isTemplate else {
      glyph.draw(in: aspectFit(glyph.size, in: rect))
      return
    }
    let config = NSImage.SymbolConfiguration(paletteColors: [tint])
    let tinted = glyph.withSymbolConfiguration(config) ?? glyph
    tinted.draw(in: aspectFit(tinted.size, in: rect))
  }

  private static func aspectFit(_ size: NSSize, in rect: NSRect) -> NSRect {
    guard size.width > 0, size.height > 0 else { return rect }
    let scale = min(rect.width / size.width, rect.height / size.height)
    let fitted = NSSize(width: size.width * scale, height: size.height * scale)
    return NSRect(
      x: rect.midX - fitted.width / 2, y: rect.midY - fitted.height / 2, width: fitted.width,
      height: fitted.height)
  }

  // MARK: Category looks

  static func symbol(for category: FileTypeCategory) -> String? {
    switch category {
    case .image: return "photo"
    case .rawPhoto: return "camera"
    case .vector: return "pencil.and.outline"
    case .video: return "film"
    case .audio: return "music.note"
    case .pdf: return "doc.richtext"
    case .plainText: return "text.alignleft"
    case .markdown: return "number"
    case .richText: return "textformat"
    case .wordProcessing: return "doc.text"
    case .spreadsheet: return "tablecells"
    case .presentation: return "chart.bar.doc.horizontal"
    case .ebook: return "book.closed"
    case .archive: return "archivebox"
    case .diskImage: return "opticaldiscdrive"
    case .installer: return "shippingbox"
    case .font: return "textformat.size"
    case .model3D: return "cube"
    case .database: return "cylinder"
    case .code: return "chevron.left.forwardslash.chevron.right"
    case .web: return "globe"
    case .data: return "curlybraces"
    case .log: return "list.bullet.rectangle"
    case .certificate: return "checkmark.seal"
    case .email: return "envelope"
    case .calendar: return "calendar"
    case .contact: return "person.crop.circle"
    case .torrent: return "arrow.down.circle"
    case .executable: return "terminal"
    case .unknown: return nil
    }
  }

  static func color(for category: FileTypeCategory) -> NSColor {
    switch category {
    case .image, .rawPhoto, .vector: return .systemTeal
    case .video: return .systemPurple
    case .audio: return .systemPink
    case .pdf: return .systemRed
    case .plainText, .markdown, .richText, .log: return .systemGray
    case .wordProcessing, .ebook: return .systemBlue
    case .spreadsheet: return .systemGreen
    case .presentation: return .systemOrange
    case .archive, .diskImage, .installer: return .systemBrown
    case .font: return .systemIndigo
    case .model3D, .database: return .systemCyan
    case .code, .executable: return .systemIndigo
    case .web: return .systemOrange
    case .data: return .systemYellow
    case .certificate: return .systemGreen
    case .email, .calendar, .contact: return .systemBlue
    case .torrent: return .systemMint
    case .unknown: return .systemGray
    }
  }
}
