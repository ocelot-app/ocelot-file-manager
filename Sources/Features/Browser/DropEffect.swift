import AppKit
import SwiftUI

extension DragDrop {
  /// What a drop does, as the pointer shows it before the button is released:
  /// nothing beside it for a move, "+" for a copy, an arrow for an alias.
  enum Effect: Equatable {
    case move, copy, alias
  }

  /// The rule `PaneModel.handleDrop` follows, asked while the pointer is over
  /// `destination`. `sameVolume` is nil until the disk has answered: most
  /// drags stay on one disk, so a move is shown meanwhile.
  static func effect(
    of origin: Origin, into destination: URL, keys: InputSnapshot, sameVolume: Bool?
  ) -> Effect {
    guard !RemoteURL.isRemote(destination) else { return .copy }  // uploads never take the original
    guard origin != .ownArchive else { return .copy }
    if keys.isCommandDown, keys.isOptionDown { return .alias }
    guard case .ownFiles = origin, !keys.isOptionDown else { return .copy }
    return sameVolume == false ? .copy : .move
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
    }
    if operations.contains(wanted) { return wanted }
    return operations.contains(.move) && !operations.contains(.copy) ? .move : .copy
  }

  /// The same for a SwiftUI target, which has no arrow before macOS 26 and shows "+".
  func proposal(allowedBy operations: NSDragOperation) -> DropProposal {
    switch operation(allowedBy: operations) {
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
    var sameVolume: Bool?
    if case .ownFiles(let first) = origin, destination.isFileURL {
      sameVolume = dropVolumes.sameVolume(
        first, destination, drag: DropVolumes.Drag(pasteboard))
    }
    return DragDrop.effect(
      of: origin, into: destination, keys: input(), sameVolume: sameVolume)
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

  /// Nil until the disk has answered.
  func sameVolume(_ item: URL, _ folder: URL, drag: Drag) -> Bool? {
    if drag != self.drag {
      self.drag = drag
      answers = [:]
    }
    switch answers[folder] {
    case .known(let same): return same
    case .pending: return nil
    case nil:
      answers[folder] = .pending
      Task { await ask(item, folder, drag: drag) }
      return nil
    }
  }

  private func ask(_ item: URL, _ folder: URL, drag: Drag) async {
    let probe = probe
    let same = try? await NetworkIO.run(timeout: Self.timeout, path: folder.path) {
      probe(item, folder)
    }
    guard drag == self.drag else { return }  // the answer is for a drag that is over
    // No answer in time counts as another disk, as it does for the drop itself.
    answers[folder] = .known(same ?? false)
  }
}
