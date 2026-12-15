import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Sets or removes a custom icon through NSWorkspace, so the system and every
/// app see it, off the main actor. The picture travels as data: an NSImage does not cross actors.
enum CustomIconService {
  enum Failure: Error, Equatable {
    /// The picture could not be read as an image.
    case notAnImage
    /// The volume or the item refused (no extended attributes, read-only, …).
    case refused
  }

  /// Images larger than this are not accepted as icons: an icon never needs
  /// more, and a hostile clipboard must not make Ocelot decode gigabytes.
  static let maxImageBytes = 50 * 1_024 * 1_024
  /// Pixels per side; a small file may declare a huge canvas, and the bytes
  /// cap alone would let it be rendered.
  static let maxImageSide = 4_096

  /// `imageData` nil removes the custom icon. Blocking: call off the main actor.
  nonisolated static func apply(_ imageData: Data?, to url: URL) throws {
    var image: NSImage?
    if let imageData {
      guard imageData.count <= maxImageBytes, fitsAnIcon(imageData),
        let decoded = NSImage(data: imageData), decoded.isValid
      else {
        throw Failure.notAnImage
      }
      image = decoded
    }
    guard NSWorkspace.shared.setIcon(image, forFile: url.path, options: []) else {
      throw Failure.refused
    }
  }

  /// The declared pixel size, read from the header before anything is decoded.
  nonisolated static func fitsAnIcon(_ imageData: Data) -> Bool {
    guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int
    else { return false }
    return width > 0 && height > 0 && width <= maxImageSide && height <= maxImageSide
  }

  /// The picture types an icon can come from (the open panel). Pictures only:
  /// a PDF is a document, not an icon.
  static let imageTypes: [UTType] = [.png, .jpeg, .heic, .tiff, .gif, .bmp, .icns, .svg, .image]
}
