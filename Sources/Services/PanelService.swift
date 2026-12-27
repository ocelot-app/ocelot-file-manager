import AppKit

/// Standard open/save panels. AppKit stays behind this adapter.
@MainActor
enum PanelService {
  /// Folder chooser (e.g. "Extract All…"). Nil when the user cancels.
  /// `message` is shown in the panel: why a folder is asked for, when no
  /// click of the user led here.
  static func chooseFolder(
    title: String, prompt: String, startingAt directory: URL?, message: String? = nil
  ) async -> URL? {
    await choose(
      title: title, prompt: prompt, startingAt: directory, files: false, message: message)
  }

  /// File-or-folder chooser (e.g. a new original for an alias). Nil when the user cancels.
  static func chooseItem(title: String, prompt: String, startingAt directory: URL?) async -> URL? {
    await choose(title: title, prompt: prompt, startingAt: directory, files: true)
  }

  /// Several files (AirDrop ▸ Choose Files…). Empty when the user cancels.
  static func chooseFiles(title: String, prompt: String) async -> [URL] {
    let panel = NSOpenPanel()
    panel.title = title
    panel.prompt = prompt
    panel.canChooseDirectories = true
    panel.canChooseFiles = true
    panel.allowsMultipleSelection = true
    return await panel.begin() == .OK ? panel.urls : []
  }

  /// An application chooser (Open With ▸ Other…), starting in /Applications.
  static func chooseApplication(title: String) async -> URL? {
    let panel = NSOpenPanel()
    panel.title = title
    panel.canChooseDirectories = false
    panel.canChooseFiles = true
    panel.allowsMultipleSelection = false
    panel.allowedContentTypes = [.application]
    panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
    return await run(panel) == .OK ? panel.url : nil
  }

  /// An image file chooser (Change Icon…). Nil when the user cancels.
  static func chooseImage(title: String) async -> URL? {
    let panel = NSOpenPanel()
    panel.title = title
    panel.canChooseDirectories = false
    panel.canChooseFiles = true
    panel.allowsMultipleSelection = false
    panel.allowedContentTypes = CustomIconService.imageTypes
    return await run(panel) == .OK ? panel.url : nil
  }

  private static func choose(
    title: String, prompt: String, startingAt directory: URL?, files: Bool, message: String? = nil
  ) async -> URL? {
    let panel = NSOpenPanel()
    panel.title = title
    if let message { panel.message = message }
    panel.prompt = prompt
    panel.canChooseDirectories = true
    panel.canChooseFiles = files
    panel.canCreateDirectories = !files
    panel.allowsMultipleSelection = false
    panel.resolvesAliases = true
    panel.directoryURL = directory
    return await run(panel) == .OK ? panel.url : nil
  }

  /// A sheet on the key window or, with another app in front, on the front
  /// file window; without any, a window of its own. Never `runModal`: the
  /// loop it starts inside a task keeps every other main-actor task waiting.
  private static func run(_ panel: NSOpenPanel) async -> NSApplication.ModalResponse {
    panel.preventsApplicationTerminationWhenModal = false
    guard let window = NSApp.keyWindow ?? WindowService.frontFileWindow else {
      return await panel.begin()
    }
    return await withCheckedContinuation { continuation in
      panel.beginSheetModal(for: window) { response in continuation.resume(returning: response) }
    }
  }
}
