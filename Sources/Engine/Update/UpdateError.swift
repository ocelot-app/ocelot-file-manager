import Foundation

/// Why a copy of the app cannot replace itself where it is.
public enum InstallBlocker: Equatable, Sendable {
  /// macOS runs an app opened straight from a download at a random read-only path.
  case translocated
  case readOnlyVolume
  /// The app or its folder belongs to someone else (installed by an administrator).
  case notWritable
  /// Built from the source code, not signed by the developer: nothing to
  /// compare a downloaded version's signature with.
  case notDeveloperBuild

  public var explanation: String {
    switch self {
    case .translocated:
      return String(
        localized:
          "Ocelot was opened from where it was downloaded. Move it to the Applications folder, open it again, and it will update itself."
      )
    case .readOnlyVolume:
      return String(localized: "Ocelot is on a disk that cannot be written to.")
    case .notWritable:
      return String(
        localized:
          "Your account may not change the folder Ocelot is in, so it cannot replace itself."
      )
    case .notDeveloperBuild:
      return String(
        localized: "This copy was not signed by the developer, so it does not update itself.")
    }
  }
}

/// Every way an update stops. Nothing is installed after any of them.
public enum UpdateError: Error, Equatable, LocalizedError {
  /// The server could not be reached, or the connection broke.
  case network(String)
  case badStatus(Int)
  /// The site publishes no updates for this copy: someone other than the
  /// developer built and signed it.
  case notOfficialBuild
  /// An address outside the site the app updates from, or a redirect to one.
  case addressNotAllowed
  case feedTooLarge
  case feedMalformed
  case signatureInvalid
  /// A valid feed for another app, another edition, or a newer feed format.
  case feedNotForThisApp
  case needsNewerSystem(String)
  case archiveSizeMismatch
  case archiveChecksumMismatch
  case unpackFailed
  /// The archive holds something other than this app in the announced version.
  case archiveContentUnexpected
  case codeSignatureInvalid
  case cannotInstallHere(InstallBlocker)
  case fileOperationsRunning
  case installFailed(String)

  public var errorDescription: String? {
    switch self {
    case .network(let reason):
      return String(localized: "The update server could not be reached: \(reason)")
    case .badStatus(let status):
      return String(localized: "The update server answered with an error (\(status)).")
    case .notOfficialBuild:
      return String(
        localized:
          "This copy of Ocelot was not built by its developer, so getocelot.app has no updates for it. Updates come from whoever built it."
      )
    case .addressNotAllowed:
      return String(localized: "The update points to an address outside getocelot.app.")
    case .feedTooLarge, .feedMalformed:
      return String(localized: "The update information could not be read.")
    case .signatureInvalid:
      return String(localized: "The update information is not signed by the developer.")
    case .feedNotForThisApp:
      return String(localized: "The update information is not for this edition of Ocelot.")
    case .needsNewerSystem(let version):
      return String(localized: "The new version needs macOS \(version) or later.")
    case .archiveSizeMismatch, .archiveChecksumMismatch:
      return String(localized: "The download is damaged or incomplete.")
    case .unpackFailed:
      return String(localized: "The download could not be unpacked.")
    case .archiveContentUnexpected:
      return String(localized: "The download is not the announced version of Ocelot.")
    case .codeSignatureInvalid:
      return String(
        localized: "The downloaded app is not signed by the developer or not notarized by Apple.")
    case .cannotInstallHere(let blocker):
      return blocker.explanation
    case .fileOperationsRunning:
      return String(localized: "Wait for the running file operations to finish, or cancel them.")
    case .installFailed(let reason):
      return String(localized: "The new version could not be put in place: \(reason)")
    }
  }
}
