import AppKit
import SwiftUI

enum TagColors {
  /// The colour tags among `tags`, in their order: the file list and the
  /// grid show only these as dots; text tags live in the Tags column and Properties.
  static func colorTags(_ tags: [String]) -> [String] {
    FinderTags.colourTags(tags)
  }

  /// A coloured dot for menus. Menus draw symbol images as monochrome
  /// templates and drop their colour, so this is a plain, non-template image.
  static func menuDot(for tag: String) -> Image {
    let diameter: CGFloat = 10
    let dot = NSImage(size: NSSize(width: diameter, height: diameter), flipped: false) { rect in
      NSColor(color(for: tag)).setFill()
      NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5)).fill()
      return true
    }
    dot.isTemplate = false
    return Image(nsImage: dot)
  }

  /// The 7 standard Finder tag colors; unknown names get a neutral dot.
  static func color(for tag: String) -> Color {
    switch tag.lowercased() {
    case "red": return .red
    case "orange": return .orange
    case "yellow": return .yellow
    case "green": return .green
    case "blue": return .blue
    case "purple": return .purple
    case "gray", "grey": return .gray
    case "accent": return .accentColor
    default: return .secondary
    }
  }
}

/// Small colored dots after a file name.
struct TagDotsView: View {
  let tags: [String]
  var body: some View {
    if !tags.isEmpty {
      HStack(spacing: -3) {
        ForEach(Array(tags.prefix(4).enumerated()), id: \.offset) { _, tag in
          Circle()
            .fill(TagColors.color(for: tag))
            .frame(width: 9, height: 9)
            .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1))
        }
      }
      .help(tags.joined(separator: ", "))
    }
  }
}
