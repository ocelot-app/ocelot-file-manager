import AppKit

/// The system Services menu: "Open in Ocelot" and "Reveal in
/// Ocelot" on files and folders selected in any app. The items are declared
/// in Info.plist (`NSServices`); macOS calls these methods by name.
final class ServicesProvider: NSObject {
  /// Folders open as tabs, files show selected in their folder.
  @MainActor static var onOpen: (([URL]) -> Void)?
  /// Everything shows selected in its folder, folders too.
  @MainActor static var onReveal: (([URL]) -> Void)?
  /// A selection larger than this is cut: the request comes from another app.
  static let maxItems = 500

  /// AppKit calls Services on the main thread.
  @MainActor @objc func openInOcelot(
    _ pasteboard: NSPasteboard, userData: String?,
    error: AutoreleasingUnsafeMutablePointer<NSString>
  ) {
    hand(pasteboard, to: Self.onOpen, error: error)
  }

  @MainActor @objc func revealInOcelot(
    _ pasteboard: NSPasteboard, userData: String?,
    error: AutoreleasingUnsafeMutablePointer<NSString>
  ) {
    hand(pasteboard, to: Self.onReveal, error: error)
  }

  @MainActor private func hand(
    _ pasteboard: NSPasteboard, to handler: (([URL]) -> Void)?,
    error: AutoreleasingUnsafeMutablePointer<NSString>
  ) {
    let urls = Self.fileURLs(on: pasteboard)
    guard !urls.isEmpty, let handler else {
      error.pointee = String(localized: "Ocelot received no files or folders.") as NSString
      return
    }
    handler(urls)
  }

  static func fileURLs(on pasteboard: NSPasteboard) -> [URL] {
    PasteboardService.fileURLs(on: pasteboard, limit: maxItems)
  }
}
