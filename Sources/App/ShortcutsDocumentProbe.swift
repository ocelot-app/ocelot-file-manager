#if DEBUG
  import Foundation

  /// `-OcelotWriteShortcutsDoc <path>` (`make docs`): writes the user guide's
  /// shortcut page and quits before any window opens.
  enum ShortcutsDocumentProbe {
    @MainActor
    static func arm(registry: CommandRegistry) {
      guard let path = DebugProbes.string("OcelotWriteShortcutsDoc") else { return }
      do {
        try ShortcutsDocument.markdown(registry: registry)
          .write(toFile: path, atomically: true, encoding: .utf8)
        exit(0)
      } catch {
        let reason = error.localizedDescription
        let message = "OcelotWriteShortcutsDoc: cannot write \(path): \(reason)\n"
        FileHandle.standardError.write(Data(message.utf8))
        exit(1)
      }
    }
  }
#endif
