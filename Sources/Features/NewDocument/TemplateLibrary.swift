import Foundation
import Observation

/// The user's templates behind New ▸ Templates. A menu cannot list
/// a folder while it opens without blocking the main thread, so the list is
/// kept current instead: listed off the main actor at launch and again
/// whenever a kqueue watcher on the folder reports a change.
@MainActor
@Observable
final class TemplateLibrary {
  static let shared = TemplateLibrary(folder: DocumentTemplates.defaultFolder)

  let folder: URL
  private(set) var templates: [URL] = []
  /// The folder holds more templates than the menu shows.
  private(set) var isTruncated = false

  @ObservationIgnored private var watcher: DirectoryWatcher?
  /// Guards against an older listing landing after a newer one.
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var refreshTask: Task<Void, Never>?

  init(folder: URL) {
    self.folder = folder
  }

  /// Re-lists the folder; once it exists, it is watched for changes.
  @discardableResult
  func refresh() -> Task<Void, Never> {
    generation &+= 1
    let current = generation
    let folder = folder
    refreshTask?.cancel()
    let task = Task { [weak self] in
      let listing = await Task.detached(priority: .utility) {
        DocumentTemplates.listTemplates(in: folder)
      }.value
      guard let self, current == self.generation, !Task.isCancelled else { return }
      self.templates = listing.templates
      self.isTruncated = listing.isTruncated
      self.watchIfPossible()
    }
    refreshTask = task
    return task
  }

  /// The templates folder, created on first use.
  func preparedFolder() async throws -> URL {
    let folder = folder
    let prepared = try await Task.detached(priority: .userInitiated) {
      try DocumentTemplates.ensureFolder(folder)
    }.value
    await refresh().value
    return prepared
  }

  func retire() {
    refreshTask?.cancel()
    watcher?.cancel()
    watcher = nil
  }

  /// A missing folder cannot be watched; the next refresh tries again.
  private func watchIfPossible() {
    guard watcher == nil else { return }
    watcher = DirectoryWatcher(url: folder) { [weak self] event in
      Task { @MainActor in self?.folderChanged(event) }
    }
  }

  private func folderChanged(_ event: DirectoryWatcher.Event) {
    if event.affectsDirectoryItself {  // renamed or deleted: watch the path afresh
      watcher?.cancel()
      watcher = nil
    }
    refresh()
  }
}
