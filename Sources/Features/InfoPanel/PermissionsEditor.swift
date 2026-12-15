import Foundation
import Observation

/// What the Info panel knows about the permissions of the items it shows:
/// read off the main actor, aggregated into one summary, re-read after
/// every change (`PaneModel.permissionsVersion`) and every listing.
@MainActor
@Observable
final class PermissionsEditor {
  private(set) var permissions: [FilePermissions] = []
  private(set) var summary: PermissionsSummary?
  /// The first item whose permissions could not be read, for the panel to say so.
  private(set) var failure: String?
  /// Edits waiting for Apply; forgotten when the panel shows other items.
  let draft = PermissionsDraft()
  private var generation = 0

  /// The items as they will be after Apply (flags and mode shown from the draft).
  var previews: [FilePermissions] {
    permissions.map { item in
      var preview = item
      preview.snapshot = draft.preview(item)
      return preview
    }
  }

  /// Symbolic links are left out: their own bits mean nothing, and the
  /// original has its own Properties.
  func load(_ urls: [URL]) async {
    generation &+= 1
    let generation = generation
    let outcome = await Task.detached(priority: .userInitiated) { Self.read(urls) }.value
    guard generation == self.generation else { return }
    permissions = outcome.permissions.filter { !$0.isSymbolicLink }
    summary = permissions.isEmpty ? nil : PermissionsSummary(permissions)
    failure = outcome.failure
  }

  private struct ReadOutcome: Sendable {
    var permissions: [FilePermissions] = []
    var failure: String?
  }

  nonisolated private static func read(_ urls: [URL]) -> ReadOutcome {
    let service = PermissionService()
    var outcome = ReadOutcome()
    for url in urls {
      do {
        outcome.permissions.append(try service.read(url))
      } catch {
        if outcome.failure == nil {
          outcome.failure = String(
            localized:
              "Permissions of “\(NameDirection.isolated(url.lastPathComponent))” could not be read: \((error as NSError).localizedDescription)"
          )
        }
      }
    }
    return outcome
  }
}
