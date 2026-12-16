import AppKit

/// The system's About panel with the full name and the notices the GPL asks
/// an interactive program to show: the licence, the absence of a warranty and
/// where to read the licence, and a link to the terms of the paid edition.
/// The copyright lines come from Info.plist.
@MainActor
enum AboutPanelService {
  /// The Info.plist key the build stamps with the day it was made (UTC).
  static let buildDateKey = "OcelotBuildDate"

  static func show() {
    let info = Bundle.main.infoDictionary
    NSApp.orderFrontStandardAboutPanel(options: [
      .applicationName: AppIdentity.fullName,
      .applicationVersion: versionText(
        version: info?["CFBundleShortVersionString"] as? String,
        buildDate: info?[buildDateKey] as? String),
      // Empty, so the panel leaves out the build number it would add in
      // brackets after the version.
      .version: "",
      .credits: credits,
    ])
  }

  /// "0.9.1 (2026-12-16)": the version and, when the build stamped one, the
  /// day it was made in UTC. A missing version reads as an unknown one.
  static func versionText(version: String?, buildDate: String?) -> String {
    let version = version ?? "?"
    guard let buildDate, !buildDate.isEmpty else { return version }
    return "\(version) (\(buildDate))"
  }

  /// Worded for both editions: the core is free software in every build.
  static var credits: NSAttributedString {
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .center
    let plain: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
      .foregroundColor: NSColor.labelColor,
      .paragraphStyle: paragraph,
    ]
    let text = NSMutableAttributedString(
      string: String(
        localized:
          "The core of Ocelot File Manager is free software: you may redistribute and modify it under the GNU General Public License v3.0, with the Ocelot Plugin Exception. It comes with ABSOLUTELY NO WARRANTY.\n\n"
      ), attributes: plain)
    text.append(link(String(localized: "License"), to: AppIdentity.licenseURL, attributes: plain))
    text.append(NSAttributedString(string: "  ·  ", attributes: plain))
    text.append(
      link(String(localized: "Source Code"), to: AppIdentity.repositoryURL, attributes: plain))
    text.append(NSAttributedString(string: "  ·  ", attributes: plain))
    text.append(link(String(localized: "Terms"), to: AppIdentity.termsURL, attributes: plain))
    return text
  }

  private static func link(
    _ title: String, to url: URL?, attributes: [NSAttributedString.Key: Any]
  ) -> NSAttributedString {
    var attributes = attributes
    attributes[.link] = url
    return NSAttributedString(string: title, attributes: attributes)
  }
}
