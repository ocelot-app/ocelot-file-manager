import Foundation

/// Sends one tool call to the running app as the private Apple Event and
/// turns what comes back, or the reason nothing did, into a reply for the
/// MCP client.
struct AppleEventClient {
  /// Long enough for the one-time Automation prompt macOS shows on the first
  /// call, when the user has to read it and answer.
  static let timeout: TimeInterval = 60

  let bundleIdentifier: String

  func send(_ request: AutomationRequest) -> AutomationEvent.Reply {
    let target = NSAppleEventDescriptor(bundleIdentifier: bundleIdentifier)
    do {
      let event = try AutomationEvent.requestDescriptor(request, target: target)
      let reply = try event.sendEvent(options: [.waitForReply], timeout: Self.timeout)
      return try AutomationEvent.reply(from: reply)
    } catch let error as AutomationInputError {
      return .failure(error.message)
    } catch {
      return .failure(Self.explain((error as NSError).code))
    }
  }

  /// The Apple Event errors a user can do something about, in their words.
  static func explain(_ code: Int) -> String {
    switch code {
    case -600, -609:  // procNotFound, connectionInvalid
      return "Ocelot File Manager is not running. Open it, then try again."
    case -1743, -1744:  // errAEEventNotPermitted, errAEEventWouldRequireUserConsent
      return """
        macOS did not allow this app to control Ocelot File Manager. Allow it in \
        System Settings > Privacy & Security > Automation, then try again.
        """
    case -1712:  // errAETimeout
      return """
        Ocelot File Manager did not answer in time. If macOS is asking whether this \
        app may control Ocelot File Manager, answer it and try again.
        """
    default:
      return "Could not reach Ocelot File Manager (Apple Event error \(code))."
    }
  }
}
