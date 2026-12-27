import Foundation
import Security

/// Code signatures as macOS itself checks them. Every call reads the bundle
/// from disk and may take a while: callers stay off the main actor.
struct SystemCodeSignature: CodeSignatureChecking {
  /// Apple's Team IDs: ten capital letters and digits. The id goes into a
  /// requirement text, so nothing else may pass.
  private static let teamIDLength = 10
  /// Every file and every nested program of the bundle, on every
  /// architecture: one changed file is enough to refuse.
  private static let validation = SecCSFlags(
    rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)

  func teamID(ofAppAt app: URL) -> String? {
    guard let code = staticCode(at: app) else { return nil }
    var information: CFDictionary?
    let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
    guard SecCodeCopySigningInformation(code, flags, &information) == errSecSuccess,
      let fields = information as? [String: Any],
      let team = fields[kSecCodeInfoTeamIdentifier as String] as? String, Self.isTeamID(team)
    else { return nil }
    return team
  }

  func check(appAt app: URL, bundleID: String, teamID: String?) throws {
    guard let code = staticCode(at: app),
      let requirement = compiledRequirement(bundleID: bundleID, teamID: teamID)
    else { throw UpdateError.codeSignatureInvalid }
    var failure: Unmanaged<CFError>?
    let status = SecStaticCodeCheckValidityWithErrors(
      code, Self.validation, requirement, &failure)
    guard status == errSecSuccess else {
      let reason = failure?.takeRetainedValue().localizedDescription ?? "status \(status)"
      NSLog("Update: the downloaded app's signature was refused: %@", reason)
      throw UpdateError.codeSignatureInvalid
    }
  }

  private func staticCode(at app: URL) -> SecStaticCode? {
    var code: SecStaticCode?
    guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess else { return nil }
    return code
  }

  /// With a team: Apple's Developer ID chain, that developer, and a
  /// notarization ticket. Without one: only the bundle id, for development
  /// builds, which carry no certificate at all.
  func requirement(bundleID: String, teamID: String?) -> String? {
    guard Self.isIdentifier(bundleID) else { return nil }
    var text = "identifier \"\(bundleID)\""
    if let teamID {
      guard Self.isTeamID(teamID) else { return nil }
      text =
        "anchor apple generic and \(text) and certificate leaf[subject.OU] = \"\(teamID)\""
        + " and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
        + " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and notarized"
    }
    return text
  }

  private func compiledRequirement(bundleID: String, teamID: String?) -> SecRequirement? {
    guard let text = requirement(bundleID: bundleID, teamID: teamID) else { return nil }
    var requirement: SecRequirement?
    guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess
    else { return nil }
    return requirement
  }

  private static func isTeamID(_ text: String) -> Bool {
    text.count == teamIDLength
      && text.allSatisfy { ("A"..."Z").contains($0) || ("0"..."9").contains($0) }
  }

  /// A bundle id's characters; a quote or a space would change the requirement's meaning.
  private static func isIdentifier(_ text: String) -> Bool {
    !text.isEmpty
      && text.allSatisfy {
        ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0)
          || $0 == "." || $0 == "-"
      }
  }
}
