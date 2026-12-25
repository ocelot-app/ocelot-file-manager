import Foundation

/// The app's names. Another Mac App Store app is called
/// "Ocelot", so the full name is "Ocelot File Manager" and every name on disk
/// or in macOS (data folder, database, temp folders, process, bundle) is the
/// system name. "Ocelot" alone is only the short menu-bar name.
public enum AppIdentity {
  public static let fullName = "Ocelot File Manager"
  public static let systemName = "OcelotFM"
  /// The released app's bundle id; a development build adds `.debug`
  /// (project.yml). It names what both kinds of build share: the Keychain
  /// items that belong to the common data folder, and the update feed.
  public static let releaseBundleID = "app.getocelot.OcelotFM"

  /// The running app's bundle id; in a test bundle that is not the app's, so
  /// code that names the app passes it in rather than reading it here.
  public static var bundleID: String { Bundle.main.bundleIdentifier ?? releaseBundleID }

  /// The public repository: every link to it is built from this one address.
  public static let repositoryAddress = "https://github.com/ocelot-app/ocelot-file-manager"
  public static var repositoryURL: URL? { URL(string: repositoryAddress) }
  /// The website; the user guide lives under `/docs/`, one page per
  /// `docs/user/<page>.md` (built by `site/build_docs.py`).
  public static let websiteAddress = "https://getocelot.app"
  /// A section of the user guide: `page` without `.html`, `section` the heading's id.
  public static func guideURL(page: String, section: String) -> URL? {
    URL(string: "\(websiteAddress)/docs/\(page).html#\(section)")
  }
  /// Where the site offers the app for download.
  public static var downloadURL: URL? { URL(string: "\(websiteAddress)/#downloads") }
  /// Where a new version is published; "Check for Updates…" opens it in a
  /// build that does not update itself.
  public static var releasesURL: URL? { URL(string: "\(repositoryAddress)/releases") }
  /// `HEAD`: the repository's default branch, whatever it is called.
  public static var licenseURL: URL? { URL(string: "\(repositoryAddress)/blob/HEAD/LICENSE") }
  /// The terms: the licence in short, what is promised and the consumer's
  /// rights.
  public static var termsURL: URL? { URL(string: "\(websiteAddress)/terms") }
}
