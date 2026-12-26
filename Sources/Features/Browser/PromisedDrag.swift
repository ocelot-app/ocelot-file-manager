import AppKit
import UniformTypeIdentifiers

/// The items of one drag that are not files on disk: archive entries, items
/// on a server. Another app gets a promise for each and asks for the files
/// when they are dropped. The first request makes all of them local at once:
/// one by one, a compressed archive would be read from its start every time.
@MainActor
final class PromisedDrag {
  private weak var model: PaneModel?
  private var urls: [URL] = []
  private var localFiles: Task<[URL: URL], Error>?
  /// One failure can fail every item of the drag; the user hears of it once.
  private var hasReported = false

  init(model: PaneModel) { self.model = model }

  func promise(_ item: FileItem) -> PromisedItem {
    add(item.url)
    return PromisedItem(item, of: self)
  }

  func add(_ url: URL) { urls.append(url) }

  /// Writes the item as `target`, the name the receiving app chose. What
  /// stands there already is never written over.
  func deliver(_ url: URL, to target: URL) async throws {
    let local = try await localFile(for: url)
    do {
      try await Task.detached(priority: .userInitiated) {
        try FileCopier().copyItem(local, to: target)
      }.value
    } catch {
      report(error)
      throw error
    }
  }

  /// The item as a file in a temporary folder, for a receiver that copies it itself.
  func localFile(for url: URL) async throws -> URL {
    do {
      let files = localFiles ?? Task { try await makeLocal() }
      localFiles = files
      guard let local = try await files.value[url] else { throw CocoaError(.userCancelled) }
      return local
    } catch {
      report(error)
      throw error
    }
  }

  /// Empty when a password prompt was shown instead: the other app cannot be
  /// kept waiting for the answer, so the user drags again once it is given.
  private func makeLocal() async throws -> [URL: URL] {
    guard let files = try await model?.localFiles(for: urls, retry: {}) else { return [:] }
    model?.window?.postRenamedDownloads(files.renamed)
    return Dictionary(zip(urls, files.urls), uniquingKeysWith: { first, _ in first })
  }

  private func report(_ error: Error) {
    guard !hasReported, (error as? CocoaError)?.code != .userCancelled else { return }
    hasReported = true
    model?.alertMessage = String(localized: "Drop failed: \(ErrorText.message(for: error))")
  }
}

/// One item on the drag pasteboard: a file promise for other apps, and the
/// private payload Ocelot's own drop targets read.
final class PromisedItem: NSFilePromiseProvider, NSFilePromiseProviderDelegate {
  private static let payloadType = NSPasteboard.PasteboardType(DragDrop.pathsType.identifier)
  /// The receiver's file coordination may block the queue it is called on.
  private static let queue = OperationQueue()

  private let url: URL
  private let name: String
  private let drag: PromisedDrag

  fileprivate init(_ item: FileItem, of drag: PromisedDrag) {
    url = item.url
    name = item.name
    self.drag = drag
    super.init()
    fileType = Self.type(of: item).identifier
    delegate = self
  }

  /// AppKit raises an exception for a type that is neither data nor a directory.
  static func type(of item: FileItem) -> UTType {
    let known = UTType(
      filenameExtension: (item.name as NSString).pathExtension,
      conformingTo: item.isDirectory ? .directory : .data)
    if let known, !known.isDynamic { return known }
    return item.isDirectory ? .folder : .data
  }

  // MARK: Pasteboard

  override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
    super.writableTypes(for: pasteboard) + [Self.payloadType]
  }

  override func writingOptions(
    forType type: NSPasteboard.PasteboardType, pasteboard: NSPasteboard
  ) -> NSPasteboard.WritingOptions {
    type == Self.payloadType ? [] : super.writingOptions(forType: type, pasteboard: pasteboard)
  }

  override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
    type == Self.payloadType
      ? DragDrop.encodeInternal([url], allowing: DragDrop.ownOperations)
      : super.pasteboardPropertyList(forType: type)
  }

  // MARK: Promise

  func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType type: String)
    -> String
  { name }

  func operationQueue(for provider: NSFilePromiseProvider) -> OperationQueue { Self.queue }

  func filePromiseProvider(
    _ provider: NSFilePromiseProvider, writePromiseTo target: URL,
    completionHandler: @escaping (Error?) -> Void
  ) {
    Task { [drag, url] in
      do {
        try await drag.deliver(url, to: target)
        completionHandler(nil)
      } catch {
        completionHandler(error)
      }
    }
  }
}
