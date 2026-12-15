import AppKit

/// The colour of the system folder icon, so a sidebar bookmark matches the
/// folders listed in the tree (macOS lets the user recolour folders, so a
/// fixed blue would not match on every Mac).
@MainActor
enum FolderIconColor {
  static let current: NSColor? = average(of: NSWorkspace.shared.icon(for: .folder))

  /// Small enough to be instant, large enough that the folder's tab and
  /// body outweigh its anti-aliased edge.
  private static let sampleSide = 32
  /// Pixels below this alpha are edges and shadow: they would grey the mean.
  private static let opaqueAlpha: CGFloat = 0.9

  /// Mean colour of the image's opaque pixels; nil when nothing is opaque.
  static func average(of image: NSImage) -> NSColor? {
    guard
      let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: sampleSide, pixelsHigh: sampleSide,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0),
      let context = NSGraphicsContext(bitmapImageRep: bitmap)
    else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    image.draw(in: NSRect(x: 0, y: 0, width: sampleSide, height: sampleSide))
    NSGraphicsContext.restoreGraphicsState()
    return mean(of: bitmap)
  }

  private static func mean(of bitmap: NSBitmapImageRep) -> NSColor? {
    var red: CGFloat = 0
    var green: CGFloat = 0
    var blue: CGFloat = 0
    var count: CGFloat = 0
    for x in 0..<bitmap.pixelsWide {
      for y in 0..<bitmap.pixelsHigh {
        guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
          pixel.alphaComponent >= opaqueAlpha
        else { continue }
        red += pixel.redComponent
        green += pixel.greenComponent
        blue += pixel.blueComponent
        count += 1
      }
    }
    guard count > 0 else { return nil }
    return NSColor(srgbRed: red / count, green: green / count, blue: blue / count, alpha: 1)
  }
}
