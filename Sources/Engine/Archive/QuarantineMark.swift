import Foundation

/// The mark macOS puts on a download (`com.apple.quarantine`): while a file
/// carries it, Gatekeeper checks an app, a disk image or an installer before
/// it first opens. What comes out of a marked archive, and what comes down
/// from a server, must carry it too, or the file looks made on this Mac.
enum QuarantineMark {
  /// The mark of `url`, nil when it has none.
  static func properties(of url: URL) throws -> [String: Any]? {
    try url.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties
  }

  static func put(_ properties: [String: Any], on url: URL) throws {
    var values = URLResourceValues()
    values.quarantineProperties = properties
    var target = url
    try target.setResourceValues(values)
  }

  /// `url` and, for a folder, everything under it.
  static func put(_ properties: [String: Any], onTree url: URL) throws {
    try put(properties, on: url)
    let items = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)
    while let item = items?.nextObject() as? URL {
      try put(properties, on: item)
    }
  }

  /// The mark of a file downloaded from `origin`, as a browser sets it.
  /// The address keeps no user name, password, query or fragment.
  static func download(from origin: URL) -> [String: Any] {
    var properties: [String: Any] = [
      // The keys and value of the system's quarantine dictionary
      // (kLSQuarantine…), spelled out: Engine links no CoreServices.
      "LSQuarantineType": "LSQuarantineTypeOtherDownload",
      "LSQuarantineAgentName": AppIdentity.fullName,
    ]
    if var parts = URLComponents(url: origin, resolvingAgainstBaseURL: false) {
      parts.user = nil
      parts.password = nil
      parts.query = nil
      parts.fragment = nil
      if let clean = parts.url { properties["LSQuarantineDataURL"] = clean }
    }
    return properties
  }
}
