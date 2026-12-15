import AppKit
import Foundation
import Observation

/// File URLs on the general pasteboard plus Ocelot's "cut" marker.
/// Stores paths only — never FileItems. Interop: NSURL objects publish
/// `public.file-url`, so Finder ⇄ Ocelot copy/paste works both ways. A cut made
/// here pastes in Finder as a COPY (Finder ignores foreign cut markers) — accepted.
@MainActor
@Observable
final class PasteboardService {
  static let shared = PasteboardService()

  private(set) var cutPaths: Set<String> = []
  private var cutChangeCount = -1
  /// The general pasteboard in the app; a named one in tests, which must
  /// never overwrite what the user copied.
  @ObservationIgnored let pasteboard: NSPasteboard

  init(pasteboard: NSPasteboard = .general) {
    self.pasteboard = pasteboard
  }

  func copy(_ urls: [URL]) {
    write(urls)
    cutPaths = []
  }

  func cut(_ urls: [URL]) {
    write(urls)
    cutPaths = Set(urls.map(\.path))
    cutChangeCount = pasteboard.changeCount
  }

  /// A move satisfied the cut when it moved any of the cut items.
  func didMove(_ movedPaths: [URL]) {
    guard isCutActive, movedPaths.contains(where: { cutPaths.contains($0.path) }) else { return }
    cutPaths = []
  }

  /// Any external pasteboard change cancels the cut.
  var isCutActive: Bool { !cutPaths.isEmpty && pasteboard.changeCount == cutChangeCount }

  /// The cut items while the cut still holds. Asking the pasteboard costs a
  /// round trip to another process: views read this once per update, not per item.
  var activeCutPaths: Set<String> { isCutActive ? cutPaths : [] }

  var hasFileURLs: Bool {
    pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
  }

  /// Far more than anyone selects and copies; a pasteboard written by another
  /// program with millions of paths stops here instead of in the pre-scan.
  static let maxPastedItems = 100_000

  func readFileURLs() -> [URL] {
    Self.fileURLs(on: pasteboard, limit: Self.maxPastedItems)
  }

  /// File URLs only (a web link is not a place on disk), each once (a path
  /// listed twice would be copied onto itself), at most `limit`.
  nonisolated static func fileURLs(on pasteboard: NSPasteboard, limit: Int) -> [URL] {
    let read =
      pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
      as? [URL] ?? []
    var seen = Set<String>()
    return read.filter(\.isFileURL)
      .map(\.standardizedFileURL)
      .filter { seen.insert($0.path).inserted }
      .prefix(limit)
      .map { $0 }
  }

  /// Plain text (e.g. "Copy Path" from the Info panel). Cancels any file cut.
  func copyString(_ string: String) {
    pasteboard.clearContents()
    pasteboard.setString(string, forType: .string)
    cutPaths = []
  }

  private func write(_ urls: [URL]) {
    pasteboard.clearContents()
    pasteboard.writeObjects(urls.map { $0 as NSURL })
  }
}
