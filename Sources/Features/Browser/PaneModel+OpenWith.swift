import Foundation
import UniformTypeIdentifiers

/// What asking the system to change a type's default app did.
enum DefaultAppChange: Sendable {
  /// The user said no in the system's confirmation: nothing changed.
  case declined
  /// It changed; `previous` is the app it had before (nil: none was set).
  case changed(previous: URL?)
}

/// Open With: which app opens a file — once, or for every file of
/// its type. There is no per-file choice: one default per type, the system's
/// (Launch Services), so Finder shows the same; each change is one Undo step.
extension PaneModel {
  /// Regular files on disk only: folders have Settings ▸ Default file manager,
  /// packages are apps or documents of their own, archive entries open
  /// through a temporary copy.
  func canChooseApp(for item: FileItem) -> Bool {
    item.url.isFileURL && !item.isDirectory && !item.isPackage && !item.isLinkToFolder
      && !isInsideArchive
  }

  /// Past the store's own answer timeout, so the store reports first.
  private static let changeAllBudget: Duration = .seconds(330)

  /// "Use for All …": every file of `item`'s type opens with `app`, system-wide.
  func changeAll(like item: FileItem, to app: URL) {
    guard let scope = Self.typeScope(for: item), let store = undo.defaultApps else { return }
    let type = scope.identifier
    let title = String(localized: "Change All")
    Task {
      await performMutation(title: title, changesFiles: false) {
        // The store blocks while the system's confirmation is open (minutes):
        // a GCD thread waits for it, never a thread of the cooperative pool.
        let change = try await NetworkIO.run(timeout: Self.changeAllBudget, path: type) {
          () -> DefaultAppChange in
          let before = store.current(forType: type)
          do {
            try store.set(app, forType: type)
          } catch DefaultAppError.declined {
            return .declined
          }
          return .changed(previous: before)
        }
        // Declined, no app before, or the same app again: nothing to undo.
        guard case .changed(let before?) = change,
          before.standardizedFileURL != app.standardizedFileURL
        else { return }
        self.undo.register(.defaultApp(title: title, type: type, app: before))
      }
    }
  }

  /// "Other…": any app, once.
  func openWithOther(_ items: [FileItem]) {
    let urls = items.map(\.url).filter(\.isFileURL)
    guard !urls.isEmpty else { return }
    Task {
      guard
        let app = await PanelService.chooseApplication(
          title: String(localized: "Choose an Application"))
      else { return }
      WorkspaceService.open(
        urls, with: .init(url: app, name: WorkspaceService.displayName(of: app)))
    }
  }

  /// The type Launch Services files `item` under — the one "Change All" changes
  /// — and whether it covers more than this kind of file: every `.ts` is an
  /// MPEG-2 transport stream to the system, TypeScript included.
  static func typeScope(for item: FileItem) -> (identifier: String, alsoCovers: String?)? {
    let ext = (item.name as NSString).pathExtension
    let systemType =
      ext.isEmpty ? item.contentTypeIdentifier.flatMap(UTType.init) : UTType(filenameExtension: ext)
    guard let systemType else { return nil }
    let differs =
      item.contentTypeIdentifier != nil && item.contentTypeIdentifier != systemType.identifier
    return (systemType.identifier, differs ? systemType.localizedDescription : nil)
  }

  /// "Use for all .pdf files" — says exactly what Change All will do.
  static func changeAllTitle(for item: FileItem) -> String {
    let ext = (item.name as NSString).pathExtension.lowercased()
    let files =
      ext.isEmpty ? String(localized: "files of this kind") : String(localized: ".\(ext) files")
    guard let others = typeScope(for: item)?.alsoCovers else {
      return String(localized: "Use for All \(files)")
    }
    return String(localized: "Use for All \(files) (\(others) too)")
  }
}
