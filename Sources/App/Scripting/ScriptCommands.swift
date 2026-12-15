import AppKit

// The sdef's commands. Each one is a thin shell around ScriptingContext,
// which holds the logic (and is what the tests drive). Direct parameters are
// declared "any", so values arrive as the script wrote them (ScriptValue).

/// `get … as alias`, `as alias list`, `as text` of items; everything else is AppKit's.
@objc(OcelotGetCommand)
final class GetScriptCommand: NSGetCommand {
  override func performDefaultImplementation() -> Any? {
    MainActor.assumeIsolated { () -> Any? in
      guard
        let type = appleEvent?.paramDescriptor(forKeyword: keyAERequestedType)?.typeCodeValue
      else { return super.performDefaultImplementation() }
      let receivers = evaluatedReceivers
      let items = (receivers as? ScriptableItem).map { [$0] } ?? receivers as? [ScriptableItem]
      guard let items,
        let answer = ScriptValue.coerced(items, to: type, single: receivers is ScriptableItem)
      else { return super.performDefaultImplementation() }
      return answer
    }
  }
}

/// `exists POSIX file "/…"` looks at the disk; references are AppKit's to evaluate.
@objc(OcelotExistsCommand)
final class ExistsScriptCommand: NSExistsCommand {
  override func performDefaultImplementation() -> Any? {
    MainActor.assumeIsolated { () -> Any? in
      guard let value = directParameter, !(value is NSScriptObjectSpecifier),
        (value as? NSAppleEventDescriptor)?.descriptorType != typeObjectSpecifier
      else { return super.performDefaultImplementation() }
      do {
        return try Self.allExist(ScriptValue.fileURLs(value))
      } catch {
        setScriptError(error)
        return nil
      }
    }
  }

  @MainActor
  private static func allExist(_ urls: [URL]) throws -> Bool {
    guard !urls.isEmpty else { return false }
    for url in urls {
      if try ScriptFileSystem.item(at: url) == nil { return false }
    }
    return true
  }
}

/// `make new Finder window [to folder]`: answered once SwiftUI opened the window.
@objc(OcelotMakeCommand)
final class MakeScriptCommand: NSScriptCommand {
  static let windowClasses = [FourCharCode(code: "brow"), FourCharCode(code: "cwin")]

  override func performDefaultImplementation() -> Any? {
    MainActor.assumeIsolated {
      let made = (arguments?["ObjectClass"] as? NSNumber)?.uint32Value
      guard let made, Self.windowClasses.contains(made) else {
        setScriptError(
          ScriptingContext.Failure.badInput(
            String(
              localized: "Scripts can make Finder windows only; Ocelot makes no files or folders.")
          ))
        return nil
      }
      let folder: URL
      do {
        folder = try ScriptingContext.folderURL(arguments?["Target"]) ?? StandardLocations.home
      } catch {
        setScriptError(error)
        return nil
      }
      suspendExecution()
      Task { @MainActor in
        do {
          let window = try await ScriptingContext.makeWindow(at: folder)
          resumeExecution(withResult: ScriptableWindow.make(window).objectSpecifier?.descriptor)
        } catch {
          setScriptError(error)
          resumeExecution(withResult: nil)
        }
      }
      return nil
    }
  }
}

/// `reveal`: the existence check runs off the main actor; the command waits
/// for it without blocking Ocelot (suspend / resume).
@objc(OcelotRevealCommand)
final class RevealScriptCommand: NSScriptCommand {
  override func performDefaultImplementation() -> Any? {
    MainActor.assumeIsolated {
      let urls: [URL]
      do {
        urls = try ScriptValue.fileURLs(directParameter)
      } catch {
        setScriptError(error)
        return nil
      }
      suspendExecution()
      Task { @MainActor in
        do { try await ScriptingContext.reveal(urls) } catch { setScriptError(error) }
        resumeExecution(withResult: nil)
      }
      return nil
    }
  }
}

@objc(OcelotSelectCommand)
final class SelectScriptCommand: NSScriptCommand {
  override func performDefaultImplementation() -> Any? {
    MainActor.assumeIsolated {
      do {
        try ScriptingContext.select(try ScriptValue.fileURLs(directParameter))
      } catch {
        setScriptError(error)
      }
      return nil
    }
  }
}

/// `open`, from scripts and from the system alike (folders handed to the
/// default file manager, "Show in Finder" relays): folders open as tabs,
/// files are shown selected in their folder.
@objc(OcelotOpenCommand)
final class OpenScriptCommand: NSScriptCommand {
  override func performDefaultImplementation() -> Any? {
    MainActor.assumeIsolated {
      do {
        try ScriptingContext.open(try ScriptValue.fileURLs(directParameter))
      } catch {
        setScriptError(error)
      }
      return nil
    }
  }
}

/// `activate [Finder window …]`: the app to the front, and the window named.
@objc(OcelotActivateCommand)
final class ActivateScriptCommand: NSScriptCommand {
  override func performDefaultImplementation() -> Any? {
    MainActor.assumeIsolated {
      WindowService.activateApp()
      guard let descriptor = directParameter as? NSAppleEventDescriptor,
        let specifier = NSScriptObjectSpecifier(descriptor: descriptor)
      else { return nil }
      guard let window = specifier.objectsByEvaluatingSpecifier as? ScriptableWindow else {
        setScriptError(
          ScriptingContext.Failure.badInput(String(localized: "Only a window can be activated.")))
        return nil
      }
      window.state.focusHostWindow?()
      return nil
    }
  }
}
