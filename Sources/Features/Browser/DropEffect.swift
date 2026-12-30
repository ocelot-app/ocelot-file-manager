import AppKit
import SwiftUI

extension DragDrop {
  /// What a drop does, as the pointer shows it before the button is released:
  /// nothing beside it for a move, "+" for a copy, an arrow for an alias. A
  /// drop that would do nothing is refused while the pointer is still over
  /// the folder, not in silence afterwards.
  enum Effect: Equatable {
    case move, copy, alias, refused
  }

  /// The rule `PaneModel.handleDrop` follows, asked while the pointer is over
  /// `destination`. `sameVolume` is nil until the disk has answered: most
  /// drags stay on one disk, so a move is shown meanwhile.
  static func effect(
    of origin: Origin, into destination: URL, keys: InputSnapshot, sameVolume: Bool?
  ) -> Effect {
    if RemoteURL.isRemote(destination) {  // uploads never take the original
      return origin == .ownServer || origin == .ownPlace ? .refused : .copy
    }
    guard destination.isFileURL else { return .refused }  // archives are read-only
    let wantsAlias = keys.isCommandDown && keys.isOptionDown
    switch origin {
    case .ownPlace: return .refused
    case .ownArchive, .ownServer:  // an alias needs an original on a disk
      return wantsAlias ? .refused : .copy
    case .otherApp:
      return wantsAlias ? .alias : .copy
    case .ownFiles:
      if wantsAlias { return .alias }
      return keys.isOptionDown || sameVolume == false ? .copy : .move
    }
  }
}

extension DragDrop.Effect {
  /// The answer to give a source that allows `operations`: one it does not
  /// allow may have the drop refused. The badge is then the nearest one, and
  /// the drop still does what the keys and the disk say.
  func operation(allowedBy operations: NSDragOperation) -> NSDragOperation {
    let wanted: NSDragOperation
    switch self {
    case .move: wanted = .move
    case .copy: wanted = .copy
    case .alias: wanted = .link
    case .refused: return []
    }
    if operations.contains(wanted) { return wanted }
    return operations.contains(.move) && !operations.contains(.copy) ? .move : .copy
  }

  /// The same for a SwiftUI target, which has no arrow before macOS 26 and shows "+".
  func proposal(allowedBy operations: NSDragOperation) -> DropProposal {
    switch operation(allowedBy: operations) {
    case []: return DropProposal(operation: .forbidden)
    case .move: return DropProposal(operation: .move)
    case .link:
      if #available(macOS 26.0, *) { return DropProposal(operation: .alias) }
      return DropProposal(operation: .copy)
    default: return DropProposal(operation: .copy)
    }
  }
}

extension PaneModel {
  /// What dropping the items on `pasteboard` into `destination` would do now.
  func dropEffect(of pasteboard: NSPasteboard, into destination: URL) -> DragDrop.Effect {
    let origin = DragDrop.origin(of: pasteboard)
    guard takesDrop(into: destination, fromServer: origin == .ownServer) else { return .refused }
    var sameVolume: Bool?
    if case .ownFiles = origin, destination.isFileURL {
      sameVolume = dropVolumes.sameVolume(
        DragDrop.ownFilesByFolder(on: pasteboard), destination,
        drag: DropVolumes.Drag(pasteboard))
    }
    return DragDrop.effect(
      of: origin, into: destination, keys: input(), sameVolume: sameVolume)
  }

  /// Where a drop on the listing itself, beside its rows, goes: the folder
  /// shown. Nil where the listing is not one folder: an archive is
  /// read-only, and search results lie in many folders, so a result dropped
  /// among them would leave its own folder for one that no row names.
  var listingDropDestination: URL? {
    isInsideArchive || showsSearchResults ? nil : currentURL
  }

  /// False while a drop would find no room: the line of waiting operations is
  /// full, an Undo runs, or a transfer with a server needs the slot for itself.
  func takesDrop(into destination: URL, fromServer: Bool) -> Bool {
    operations.acceptsTransfer(into: destination) && !(fromServer && operations.isRunning)
  }
}

/// Whether the dragged items are on the disk of the folder under the pointer.
/// Asked on every move of the pointer, on the main thread, while the answer
/// needs a stat that a dead share never returns from: so each folder is looked
/// at once per drag, in the background, and the next move sees the answer.
@MainActor
final class DropVolumes {
  static let shared = DropVolumes()

  /// One drag: the pasteboard's change count grows with each.
  struct Drag: Equatable {
    let pasteboard: NSPasteboard.Name
    let changeCount: Int

    init(_ pasteboard: NSPasteboard) {
      self.pasteboard = pasteboard.name
      changeCount = pasteboard.changeCount
    }
  }

  private enum Answer {
    case pending
    case known(Bool)
  }

  /// A badge is of use only while the pointer is still there.
  private static let timeout = Duration.seconds(2)

  private let probe: @Sendable (URL, URL) -> Bool
  private var drag: Drag?
  private var answers: [URL: Answer] = [:]

  init(probe: @escaping @Sendable (URL, URL) -> Bool = { FSIdentity.sameVolume($0, $1) }) {
    self.probe = probe
  }

  /// Whether every item is on the folder's disk, as the drop itself asks:
  /// one item from another disk makes the whole drop a copy. Nil until the
  /// disk has answered. `items` is read only the first time.
  func sameVolume(_ items: @autoclosure () -> [URL], _ folder: URL, drag: Drag) -> Bool? {
    if drag != self.drag {
      self.drag = drag
      answers = [:]
    }
    switch answers[folder] {
    case .known(let same): return same
    case .pending: return nil
    case nil:
      answers[folder] = .pending
      let items = items()
      Task { await ask(items, folder, drag: drag) }
      return nil
    }
  }

  private func ask(_ items: [URL], _ folder: URL, drag: Drag) async {
    let probe = probe
    let same = try? await NetworkIO.run(timeout: Self.timeout, path: folder.path) {
      items.allSatisfy { probe($0, folder) }
    }
    guard drag == self.drag else { return }  // the answer is for a drag that is over
    // No answer in time counts as another disk, as it does for the drop itself.
    answers[folder] = .known(same ?? false)
  }
}
