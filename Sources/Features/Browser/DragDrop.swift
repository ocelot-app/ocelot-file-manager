import AppKit
import CoreTransferable
import Foundation
import UniformTypeIdentifiers

/// Drag payloads. Internal drags carry ALL selected paths in a private type so
/// multi-item drops work inside Ocelot; the same provider also registers the
/// first item as a plain file URL so Finder and other apps accept the drop.
enum DragDrop {
  static let pathsType = UTType(exportedAs: "dev.ocelot.paths")
  static let tabType = UTType(exportedAs: "dev.ocelot.tab")
  /// What a folder takes: this process's items, or another app's file.
  static let fileTypes: [UTType] = [pathsType, .fileURL]
  /// Proves a payload came from THIS process. The private type alone proves
  /// nothing: any app can put it on its drag pasteboard, naming files the user
  /// never dragged, and an "internal" drop would MOVE them. A foreign payload
  /// is ignored; the drop then sees only the public file URL the sender offers.
  static let sessionNonce = UUID().uuidString

  /// The private payload: absolute URL strings, so archive entries round-trip too.
  struct InternalPayload: Codable {
    var nonce: String
    var urls: [String]
    /// What the source allows (`NSDragOperation`): SwiftUI's drop targets are not told.
    var operations: UInt
  }

  /// What a drop inside Ocelot may do with files on disk.
  static let ownOperations: NSDragOperation = [.move, .copy, .link]

  /// Built ONLY inside an onDrag closure (never eagerly in body). Items that
  /// are not files on disk (archive entries) travel as a file representation
  /// that is produced on drop through `localCopy`, so Finder receives a real file.
  /// `operations`: SwiftUI's `onDrag` allows a copy only.
  static func provider(
    for urls: [URL], allowing operations: NSDragOperation = .copy,
    localCopy: @escaping @Sendable (URL) async throws -> URL
  ) -> NSItemProvider {
    guard let first = urls.first else { return NSItemProvider() }
    let provider: NSItemProvider
    if first.isFileURL {
      provider = NSItemProvider(object: first as NSURL)
    } else {
      provider = NSItemProvider()
      let type =
        UTType(filenameExtension: (ArchiveURL.name(of: first) as NSString).pathExtension) ?? .data
      provider.suggestedName = ArchiveURL.name(of: first)
      provider.registerFileRepresentation(
        forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all
      ) { completion in
        let progress = Progress(totalUnitCount: 1)
        Task {
          do {
            let local = try await localCopy(first)
            progress.completedUnitCount = 1
            completion(local, false, nil)
          } catch {
            completion(nil, false, error)
          }
        }
        return progress
      }
    }
    if let data = encodeInternal(urls, allowing: operations) {
      provider.registerDataRepresentation(forTypeIdentifier: pathsType.identifier, visibility: .all)
      { completion in
        completion(data, nil)
        return nil
      }
    }
    return provider
  }

  /// One item alone, for a list that asks each selected row for its own.
  static func provider(
    for url: URL, in model: PaneModel, allowing operations: NSDragOperation
  ) -> NSItemProvider {
    provider(
      for: [url], allowing: operations,
      localCopy: { [model] url in try await model.localCopyForDrag(url) })
  }

  static func encodeInternal(_ urls: [URL], allowing operations: NSDragOperation) -> Data? {
    try? JSONEncoder().encode(
      InternalPayload(
        nonce: sessionNonce, urls: urls.map(\.absoluteString), operations: operations.rawValue))
  }

  /// The dragged URLs when `data` is this process's payload; nil for anything
  /// else (another process, another build, a crafted pasteboard).
  static func decodeInternal(_ data: Data) -> [URL]? {
    ownPayload(data).map { decode($0.urls) }
  }

  private static func ownPayload(_ data: Data) -> InternalPayload? {
    guard let payload = try? JSONDecoder().decode(InternalPayload.self, from: data),
      payload.nonce == sessionNonce
    else { return nil }
    return payload
  }

  /// Files on disk, archive entries and items of the user's servers only:
  /// nothing else can be dropped into a folder.
  static func decode(_ strings: [String]) -> [URL] {
    strings.compactMap { text in
      guard let url = URL(string: text) else { return nil }
      let isKnown =
        url.isFileURL || ArchiveURL.isArchiveURL(url)
        || RemoteServer.schemes.contains(url.scheme ?? "")
      return isKnown ? url : nil
    }
  }

  static let tabStringPrefix = "ocelot-tab:"

  static func tabProvider(for tabID: UUID) -> NSItemProvider {
    // A plain string object first: a provider with only a custom representation
    // may not start a drag session; the string also serves as a fallback payload.
    let provider = NSItemProvider(object: (tabStringPrefix + tabID.uuidString) as NSString)
    let data = Data(tabID.uuidString.utf8)
    // `.all`, not `.ownProcess`: drop targets receive providers rebuilt from the
    // drag pasteboard, where own-process-only data never lands.
    provider.registerDataRepresentation(forTypeIdentifier: tabType.identifier, visibility: .all) {
      completion in
      completion(data, nil)
      return nil
    }
    return provider
  }
}

extension DragDrop {
  /// The system's drag pasteboard; a test puts its own here.
  @MainActor static var dragPasteboard = NSPasteboard(name: .drag)

  /// This process's own drag payload, verified; nil for any other sender.
  static func ownURLs(on pasteboard: NSPasteboard) -> [URL]? {
    let type = NSPasteboard.PasteboardType(pathsType.identifier)
    let urls = (pasteboard.pasteboardItems ?? [])
      .compactMap { $0.data(forType: type) }
      .compactMap { decodeInternal($0) }
      .flatMap { $0 }
    return urls.isEmpty ? nil : urls
  }

  /// All dragged items: this process's own, else the files another app names.
  static func droppedItems(on pasteboard: NSPasteboard) -> DroppedItems {
    if let own = ownURLs(on: pasteboard) { return DroppedItems(urls: own, isInternal: true) }
    let files = (pasteboard.pasteboardItems ?? [])
      .compactMap { $0.string(forType: .fileURL) }
      .compactMap { URL(string: $0) }
      .filter(\.isFileURL)
    return DroppedItems(urls: files)
  }

  /// A tab of the tab bar; its id may travel as a string alone.
  static func carriesTab(_ pasteboard: NSPasteboard) -> Bool {
    let type = NSPasteboard.PasteboardType(tabType.identifier)
    if pasteboard.availableType(from: [type]) != nil { return true }
    guard pasteboard.availableType(from: [.fileURL]) == nil else { return false }
    return pasteboard.string(forType: .string)?.hasPrefix(tabStringPrefix) ?? false
  }

  /// Where the dragged items come from, which decides what a drop does.
  enum Origin: Equatable {
    /// Files on disk dragged inside Ocelot: a drop within their disk moves them.
    case ownFiles(first: URL)
    /// Entries of an archive, which is read-only: a drop copies them out.
    case ownArchive
    /// Items on a server: a drop into a folder on disk downloads them.
    case ownServer
    /// Nothing that can be copied: a computer or a share of the network's list.
    case ownPlace
    case otherApp
  }

  /// Asked on every move of the pointer, so it reads one item's payload,
  /// the first, however many are dragged: one drag never mixes files with
  /// archive entries.
  static func origin(of pasteboard: NSPasteboard) -> Origin {
    let type = NSPasteboard.PasteboardType(pathsType.identifier)
    guard let data = pasteboard.data(forType: type), let own = decodeInternal(data) else {
      return .otherApp
    }
    guard let first = own.first else { return .ownPlace }
    if first.isFileURL { return .ownFiles(first: first) }
    return RemoteURL.isRemote(first) ? .ownServer : .ownArchive
  }

  /// The files on disk an Ocelot drag carries, one per folder they lie in:
  /// enough to know their disks. Read once per drag and target folder.
  static func ownFilesByFolder(on pasteboard: NSPasteboard) -> [URL] {
    let type = NSPasteboard.PasteboardType(pathsType.identifier)
    guard let data = pasteboard.data(forType: type), let own = decodeInternal(data) else {
      return []
    }
    var folders = Set<String>()
    return own.filter {
      $0.isFileURL && folders.insert($0.deletingLastPathComponent().path).inserted
    }
  }

  /// What the source of the drag on `pasteboard` allows, for a target SwiftUI
  /// does not tell. Another app is only known to allow a copy.
  static func allowedOperations(on pasteboard: NSPasteboard) -> NSDragOperation {
    let type = NSPasteboard.PasteboardType(pathsType.identifier)
    guard let data = pasteboard.data(forType: type), let payload = ownPayload(data) else {
      return .copy
    }
    return NSDragOperation(rawValue: payload.operations)
  }

  /// For SwiftUI's drop targets, called while the drop is handled. Ocelot's
  /// own items are read from the drag pasteboard: for an item that is also
  /// a file promise (PromisedItem) SwiftUI hands over an empty provider.
  @MainActor
  static func receive(
    _ providers: [NSItemProvider], _ action: @escaping @MainActor (DroppedItems) -> Void
  ) {
    if let own = ownURLs(on: dragPasteboard) {
      return action(DroppedItems(urls: own, isInternal: true))
    }
    Task { action(await extract(from: providers)) }
  }

  /// Reads a drop's item providers (legacy `onDrop` API) into one payload.
  /// Used where `dropDestination` proved unreliable (tab bar inside a scroll view).
  static func extract(from providers: [NSItemProvider]) async -> DroppedItems {
    var result = DroppedItems()
    for provider in providers {
      if provider.hasItemConformingToTypeIdentifier(tabType.identifier) {
        if let data = await loadData(provider, tabType.identifier) {
          result.tabID = UUID(uuidString: String(decoding: data, as: UTF8.self))
        }
      } else if provider.hasItemConformingToTypeIdentifier(pathsType.identifier) {
        // Before plain text: a text file dragged out of an archive offers both.
        if let data = await loadData(provider, pathsType.identifier),
          let urls = decodeInternal(data)
        {
          result.urls += urls
          result.isInternal = true
        }
      } else if provider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier)
        || provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
      {
        // Fallback: the tab id travelled as a string.
        let type =
          provider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier)
          ? UTType.utf8PlainText.identifier : UTType.plainText.identifier
        if let data = await loadData(provider, type) {
          let text = String(decoding: data, as: UTF8.self)
          if text.hasPrefix(tabStringPrefix) {
            result.tabID = UUID(uuidString: String(text.dropFirst(tabStringPrefix.count)))
          }
        }
      } else if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
        if let data = await loadData(provider, UTType.fileURL.identifier),
          let url = URL(dataRepresentation: data, relativeTo: nil)
        {
          result.urls.append(url)
        }
      }
    }
    return result
  }

  private static func loadData(_ provider: NSItemProvider, _ type: String) async -> Data? {
    await withCheckedContinuation { continuation in
      _ = provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
        continuation.resume(returning: data)
      }
    }
  }
}

/// What a drop target receives: file URLs (internal multi-item or external
/// single items, merged by the handler) or a tab being reordered.
struct DroppedItems: Transferable {
  var urls: [URL] = []
  var isInternal = false
  var tabID: UUID? = nil

  static var transferRepresentation: some TransferRepresentation {
    DataRepresentation(importedContentType: DragDrop.pathsType) { data in
      // foreign payload: nothing to drop
      guard let urls = DragDrop.decodeInternal(data) else { return DroppedItems() }
      return DroppedItems(urls: urls, isInternal: true)
    }
    DataRepresentation(importedContentType: DragDrop.tabType) { data in
      DroppedItems(tabID: UUID(uuidString: String(decoding: data, as: UTF8.self)))
    }
    ProxyRepresentation { (url: URL) in
      DroppedItems(urls: [url], isInternal: false)
    }
  }

  /// Flattens what `dropDestination` hands over (one element per dragged item).
  static func merge(_ items: [DroppedItems]) -> DroppedItems {
    var merged = DroppedItems()
    for item in items {
      merged.urls += item.urls
      merged.isInternal = merged.isInternal || item.isInternal
      merged.tabID = merged.tabID ?? item.tabID
    }
    return merged
  }
}
