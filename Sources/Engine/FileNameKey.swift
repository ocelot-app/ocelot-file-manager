import Foundation

/// The name a volume actually stores, as a comparable key: two names with
/// equal keys are one file there. APFS and HFS+ never tell Unicode forms
/// apart (NFC "é" = NFD "e\u{301}"), and by default fold case the full
/// Unicode way: "ß" = "ss", "ﬁ" = "fi", "ς" = "σ". `lowercased()` does not
/// fold those, so a check built on it lets two such names through and the
/// second one lands on the first on disk.
public enum FileNameKey {
  public static func key(_ name: String, caseSensitive: Bool) -> String {
    let decomposed = name.decomposedStringWithCanonicalMapping
    guard !caseSensitive else { return decomposed }
    return decomposed.folding(options: .caseInsensitive, locale: nil)
      .decomposedStringWithCanonicalMapping
  }

  /// The first pair of `names` that would be one file on a volume that
  /// folds case (the default on a Mac), or nil when all are distinct there.
  public static func firstClash(in names: [String]) -> (first: String, second: String)? {
    var byKey: [String: String] = [:]
    for name in names {
      let key = key(name, caseSensitive: false)
      if let earlier = byKey[key] { return (earlier, name) }
      byKey[key] = name
    }
    return nil
  }
}
