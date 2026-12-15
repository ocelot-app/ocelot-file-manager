import AppKit

/// Selection inside the inline rename field: the stem without extension,
/// which is what a rename usually changes.
@MainActor
enum TextSelectionService {
  static func selectStem(of name: String, isDirectory: Bool) {
    guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView,
      editor.string == name
    else { return }
    editor.setSelectedRange(stemRange(of: name, isDirectory: isDirectory))
  }

  /// What inline rename selects: the name without its extension ("Untitled 2"
  /// of "Untitled 2.docx"), the whole name for folders and dot-files.
  static func stemRange(of name: String, isDirectory: Bool) -> NSRange {
    let stem = isDirectory ? name : (name as NSString).deletingPathExtension
    return NSRange(location: 0, length: (stem.isEmpty ? name : stem).utf16.count)
  }
}
