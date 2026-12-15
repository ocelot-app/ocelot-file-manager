import AppKit

/// The system's About panel with the full name and the notices the GPL asks
/// an interactive program to show: the licence, the absence of a warranty and
/// where to read the licence, and a link to the terms of the paid edition.
/// The copyright line comes from Info.plist.
@MainActor
enum AboutPanelService {
  static func show() {
    NSApp.orderFrontStandardAboutPanel(options: [
      .applicationName: AppIdentity.fullName,
      .credits: credits,
    ])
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
