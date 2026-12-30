import Foundation

/// File ▸ New ▸: a new document or a copy of a user template
/// appears in this folder, selected and in inline rename. One Undo step
/// moves it to the Trash.
extension PaneModel {
  func createNewDocument(_ kind: DocumentKind) {
    let title = String(localized: "New Document")
    Task {
      await performMutation(title: title) {
        let contents = try await Task.detached(priority: .userInitiated) {
          try DocumentTemplates.contents(of: kind)
        }.value
        let provider = try self.providers.require(self.currentURL)
        let created = try await provider.createFile(
          in: self.currentURL, name: kind.defaultFileName, contents: contents)
        await self.didCreate(created, title: title)
      }
    }
  }

  /// Copies `template` as is — never opened or run; a symlink stays a symlink.
  func createFromTemplate(_ template: URL) {
    let title = String(localized: "New Document")
    Task {
      await performMutation(title: title) {
        let provider = try self.providers.require(self.currentURL)
        guard !self.isRemote else {
          // The server's own copy takes a server's item: a file of this Mac is uploaded.
          let created = try await provider.upload(template, into: self.currentURL) { _, _ in }
          await self.didCreate(created, title: title)
          return
        }
        guard let created = try await provider.copy([template], into: self.currentURL).first else {
          return
        }
        await self.didCreate(created, title: title)
      }
    }
  }

  func openTemplatesFolder() {
    Task {
      do {
        navigate(to: try await templates.preparedFolder())
      } catch {
        alertMessage = String(
          localized: "The Templates folder cannot be opened: \(ErrorText.message(for: error))")
      }
    }
  }

  private func didCreate(_ url: URL, title: String) async {
    undo.register(.create(title: title, [.disposable(url)]))
    await reloadAndWait()
    selectNewItem(url.path)
  }
}
