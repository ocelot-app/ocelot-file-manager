import Foundation
import Observation

/// The "Allow AI assistants" switch: what Settings shows, saved through
/// `AutomationAccessStore`, which the MCP endpoint asks on every call.
@MainActor
@Observable
final class AIAssistantAccess {
  let store: AutomationAccessStore
  private(set) var isAllowed = false
  /// Why the last change could not be saved; nil once one is.
  private(set) var saveError: String?
  /// Counts the user's changes: once there is one, it is what the switch
  /// shows, whatever a load reads; a failed save that answers after a newer
  /// change must not undo it.
  @ObservationIgnored private var generation = 0
  /// The last save, for tests to wait on.
  @ObservationIgnored private(set) var pendingSave: Task<Void, Never>?

  init(store: AutomationAccessStore) {
    self.store = store
  }

  /// What the file says, until the user changes the switch: a read that
  /// answers after a change may predate its save.
  func load() async {
    guard generation == 0 else { return }
    let allowed = await store.isAllowed()
    guard generation == 0 else { return }
    isAllowed = allowed
  }

  func setAllowed(_ allowed: Bool) {
    generation += 1
    let change = generation
    isAllowed = allowed
    saveError = nil
    pendingSave = Task { [store] in
      do {
        try await store.setAllowed(allowed, generation: change)
      } catch {
        guard change == generation else { return }
        isAllowed = !allowed
        saveError = String(localized: "Could not save the setting: \(error.localizedDescription)")
      }
    }
  }
}
