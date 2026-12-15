import Foundation

/// Receives the private Apple Event of the `ocelot-mcp` helper. macOS lets
/// it through only after the user allowed the sending app to control Ocelot
/// (Automation); even so the request is checked again here, since any
/// allowed sender can build one, and Ocelot's own switch (Settings ▸ General ▸
/// AI assistants) comes first. The answer may take a moment (a folder on a
/// slow disk), so the event is suspended rather than answered on the spot.
@MainActor
final class AutomationEndpoint: NSObject {
  static let shared = AutomationEndpoint()
  /// Nil until `install`: every event is refused before the app is set up.
  private var access: AutomationAccessStore?

  func install(access: AutomationAccessStore) {
    self.access = access
    NSAppleEventManager.shared().setEventHandler(
      self, andSelector: #selector(handle(_:withReply:)),
      forEventClass: AutomationEvent.eventClass, andEventID: AutomationEvent.eventID)
  }

  @objc private func handle(
    _ event: NSAppleEventDescriptor, withReply reply: NSAppleEventDescriptor
  ) {
    let manager = NSAppleEventManager.shared()
    guard let suspension = manager.suspendCurrentAppleEvent() else {
      AutomationEvent.fill(reply, with: .failure("Ocelot File Manager could not take the request."))
      return
    }
    Task { @MainActor [access] in
      let outcome = await Self.answer(event, access: access)
      AutomationEvent.fill(manager.replyAppleEvent(forSuspensionID: suspension), with: outcome)
      manager.resume(withSuspensionID: suspension)
    }
  }

  /// The answer to one event: refused while assistants are off, else the
  /// request checked again, then performed.
  static func answer(_ event: NSAppleEventDescriptor, access: AutomationAccessStore?) async
    -> AutomationEvent.Reply
  {
    guard let access, await access.isAllowed() else {
      return .failure(
        String(
          localized:
            "AI assistants are turned off in Ocelot File Manager. The user can turn them on in Settings ▸ General ▸ AI assistants (MCP)."
        ))
    }
    do {
      return await AutomationTools.perform(try AutomationEvent.request(from: event))
    } catch {
      return .failure((error as? AutomationInputError)?.message ?? error.localizedDescription)
    }
  }
}
