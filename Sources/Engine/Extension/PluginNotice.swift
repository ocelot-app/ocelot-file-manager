import Foundation

/// A plugin's `notify`, and the plugin it came from. The runtime fills in
/// the name from the manifest it loaded, never from the call: the window
/// shows it under a label of the app's own, so a plugin's text can never
/// read as the app speaking.
public struct PluginNotice: Equatable, Sendable {
  /// The manifest's name, as Settings ▸ Plugins lists the plugin.
  public let plugin: String
  public let title: String
  public let body: String
  public let level: NoticeLevel

  public init(plugin: String, title: String, body: String, level: NoticeLevel) {
    self.plugin = plugin
    self.title = title
    self.body = body
    self.level = level
  }
}
