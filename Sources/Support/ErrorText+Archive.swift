import Foundation

/// What the user is told about an archive that could not be listed or extracted.
extension ErrorText {
  static func message(for error: ArchiveReadError) -> String {
    switch error {
    case .encryptedUnsupported:
      return String(
        localized: "This archive is encrypted. Ocelot cannot open encrypted 7z or RAR archives.")
    case .passwordRequired, .wrongPassword:
      return String(localized: "This archive needs a password.")
    case .truncated:
      return String(localized: "The archive is incomplete or damaged.")
    case .corrupt(let reason):
      return String(localized: "The archive could not be read (\(reason)).")
    case .unsupportedEntry(let what):
      return String(localized: "Unsupported archive content: \(what).")
    case .integrity(let reason):
      return String(localized: "The archive failed verification: \(reason).")
    case .toolFailed(_, let message):
      return message.isEmpty ? String(localized: "The archive could not be read.") : message
    case .timedOut:
      return String(localized: "Reading the archive took too long.")
    case .wouldFillStartupDisk:
      return String(
        localized:
          "An item in the archive is larger than the archive says. Extraction stopped before the startup disk was full, and what it wrote was removed."
      )
    }
  }
}
