import Foundation

/// File names and text direction. Two invisible characters, LEFT-TO-RIGHT
/// OVERRIDE (U+202D) and RIGHT-TO-LEFT OVERRIDE (U+202E), force the letters
/// after them into the other order: `photo‮gpj.app` ends in `.app` on disk
/// yet reads "photoppa.jpg". No ordinary name needs them (Arabic and Hebrew
/// set their direction by their letters), so a name with one is shown with a
/// visible marker in its place and the letters in their real order. The
/// other direction marks (embeddings, isolates, LRM/RLM) occur in ordinary
/// names and are left alone.
///
/// Control characters are shown too: a name may hold a carriage return
/// (the folder-icon file is "Icon" + CR) or a tab, and drawn as they are
/// they break the line or vanish. Each is drawn as its symbol from Unicode's
/// Control Pictures block ("Icon␍"); the name on disk is never changed.
public enum NameDirection {
  /// The overriding characters and the label shown in their place.
  public static let overrides: [Unicode.Scalar: String] = [
    "\u{202D}": "LRO", "\u{202E}": "RLO",
  ]

  public enum Part: Equatable, Sendable {
    case text(String)
    case marker(String)
  }

  public static func hasOverride(_ name: String) -> Bool {
    name.unicodeScalars.contains { overrides[$0] != nil }
  }

  /// The name with each control character (U+0000–U+001F, DELETE) drawn as
  /// its Control Pictures symbol (U+2400–U+241F, U+2421); other names come
  /// back unchanged.
  public static func visibleControls(_ name: String) -> String {
    guard name.unicodeScalars.contains(where: isControl) else { return name }
    var shown = String.UnicodeScalarView()
    for scalar in name.unicodeScalars {
      shown.append(isControl(scalar) ? picture(of: scalar) : scalar)
    }
    return String(shown)
  }

  /// A C0 control character or DELETE: what `visibleControls` replaces.
  public static func isControl(_ scalar: Unicode.Scalar) -> Bool {
    scalar.value < 0x20 || scalar.value == 0x7F
  }

  /// SYMBOL FOR <name>: U+2400 + the code for C0 controls, U+2421 for DELETE.
  private static func picture(of scalar: Unicode.Scalar) -> Unicode.Scalar {
    let value: UInt32 = scalar.value == 0x7F ? 0x2421 : 0x2400 + scalar.value
    return Unicode.Scalar(value) ?? scalar
  }

  /// The name split around its overriding characters, in logical order: what
  /// a view draws, the text as text (control characters made visible) and
  /// each override as a marker.
  public static func parts(of name: String) -> [Part] {
    var parts: [Part] = []
    var text = String.UnicodeScalarView()
    for scalar in visibleControls(name).unicodeScalars {
      guard let label = overrides[scalar] else {
        text.append(scalar)
        continue
      }
      if !text.isEmpty { parts.append(.text(String(text))) }
      text = String.UnicodeScalarView()
      parts.append(.marker(label))
    }
    if !text.isEmpty { parts.append(.text(String(text))) }
    return parts
  }

  /// One line of plain text for views that cannot draw a marker chip
  /// (captions, Properties): `photo[RLO]gpj.app`, `Icon␍`.
  public static func plain(_ name: String) -> String {
    guard hasOverride(name) else { return visibleControls(name) }
    return parts(of: name).map { part in
      switch part {
      case .text(let text): return text
      case .marker(let label): return "[\(label)]"
      }
    }.joined()
  }

  /// A name placed inside a sentence ("Move “name” to the Trash?"), wrapped
  /// in FIRST STRONG ISOLATE … POP DIRECTIONAL ISOLATE when it carries
  /// right-to-left letters or direction controls, so it cannot reorder the
  /// words around it. Other names come back unchanged.
  public static func isolated(_ name: String) -> String {
    let shown = visibleControls(name)
    guard shown.unicodeScalars.contains(where: affectsSurroundings) else { return shown }
    return "\u{2068}" + shown + "\u{2069}"
  }

  /// Right-to-left letters (Hebrew, Arabic and their presentation forms) and
  /// the explicit direction controls.
  private static func affectsSurroundings(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF: return true
    case 0x200E, 0x200F, 0x061C, 0x202A...0x202E, 0x2066...0x2069: return true
    default: return false
    }
  }
}
