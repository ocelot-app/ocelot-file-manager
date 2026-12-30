import CoreFoundation
import Foundation
import os

/// Lists the shared folders of an SMB or AFP server through the system's own
/// network file plugin (`/System/Library/Filesystems/NetFSPlugins`), the
/// interface NetFSPlugin.h publishes: open a session, enumerate the shares,
/// close. Nothing is mounted and no system sheet appears. Every call blocks
/// on the network: run it off the main actor, under a timeout.
enum NetFSShareLister {
  struct Listing {
    let shares: [NetworkShare]
    let connectedAs: NetworkConnectedAs
  }

  /// One way in: the session options and what it is called above the shares.
  struct Attempt {
    let options: [String: Any]
    let connectedAs: NetworkConnectedAs

    /// For the log: which way, never the name a person typed.
    var logName: String {
      if options[Keys.useAuthenticationInfo] != nil { return "authentication info" }
      if options[Keys.useKerberos] != nil { return "Kerberos" }
      switch connectedAs {
      case .guest: return "guest"
      case .account, .appleAccount, .notConnected: return "the system's own sign-in"
      case .user: return "a named user"
      }
    }
  }

  /// The shares `signIn` may see on `server` (`smb://host/`). Automatic tries
  /// what asks nothing, in turn: the account the system holds (Kerberos, the
  /// Apple Account a Mac shares with this one), then guest access — the
  /// order that asks nothing of the user until nothing else works; only a
  /// server that allows neither asks for a name and password.
  static func shares(of server: URL, signIn: NetworkSignIn) throws -> Listing {
    guard let scheme = server.scheme?.lowercased(), NetworkServer.listedSchemes.contains(scheme)
    else { throw NetworkServerError.failed(status: ENOTSUP) }
    let info = try serverInfo(of: server, scheme: scheme)
    var failures: [Failure] = []
    for attempt in try attempts(for: signIn, serverInfo: info) {
      switch try open(server, scheme: scheme, options: attempt.options) {
      case .success(let session):
        log.notice("\(attempt.logName, privacy: .public) connected")
        return Listing(
          shares: session.shares, connectedAs: connectedAs(attempt, user: session.user))
      case .failure(let failure):
        log.notice(
          "\(attempt.logName, privacy: .public) failed with \(failure.status, privacy: .public); server: \(summary(of: info), privacy: .public)"
        )
        failures.append(Failure(connectedAs: attempt.connectedAs, status: failure.status))
      }
    }
    throw error(after: failures, signIn: signIn, serverInfo: info)
  }

  /// The server's flags and mechanisms for the log; nothing that names a person.
  private static func summary(of info: [String: Any]) -> String {
    let flags = [Keys.supportsGuest, Keys.guestOnly, Keys.supportsKerberos]
      .map { "\($0)=\(flag(info, $0))" }
    let mechs = info[Keys.mechTypes].map { "\(type(of: $0)):\($0)" } ?? "-"
    return (flags + ["mechs=\(mechs)", "keys=\(info.keys.sorted().joined(separator: ","))"])
      .joined(separator: " ")
  }

  /// One way in that did not work, and the status it gave.
  struct Failure {
    let connectedAs: NetworkConnectedAs
    let status: Int32
  }

  /// What to report once every way in failed: the sign-in form — with what
  /// happened to a guest, who may try again — or the server's own error.
  /// A guest turned away ("account restricted") gets the form too, never a
  /// dead end with only Retry.
  static func error(after failures: [Failure], signIn: NetworkSignIn, serverInfo: [String: Any])
    -> NetworkServerError
  {
    let lastStatus = failures.last?.status ?? EAUTH
    let guest: NetworkGuestAccess
    if let guestFailure = failures.last(where: { $0.connectedAs == .guest }) {
      guest = .refused(status: guestFailure.status)
    } else if flag(serverInfo, Keys.supportsGuest) || flag(serverInfo, Keys.guestOnly) {
      guest = .offered
    } else {
      guest = .unavailable
    }
    let canUseAppleAccount = offersAppleAccount(serverInfo)
    if case .user = signIn, NetworkStatus.isAuthentication(lastStatus) {
      return .signInRequired(
        guest: guest, refused: lastStatus, canUseAppleAccount: canUseAppleAccount)
    }
    // A password helps only where the server turned someone away: a server
    // that broke off or refused the connection does so for every account.
    let turnedAway = failures.contains {
      NetworkStatus.isAuthentication($0.status)
        || ($0.connectedAs == .guest && $0.status == NetworkStatus.accountRestricted)
    }
    if failures.isEmpty || turnedAway {
      return .signInRequired(guest: guest, refused: nil, canUseAppleAccount: canUseAppleAccount)
    }
    return .failed(status: lastStatus)
  }

  private static let log = Logger(subsystem: "app.getocelot.OcelotFM", category: "NetFS")

  /// The ways in to try for a sign-in, given what the server offers.
  /// Automatic starts with no way named at all: the system then signs in
  /// with what it already holds for that server — the Apple Account two
  /// Macs share, a Kerberos ticket, a session another mount opened —
  /// which the server's info does not announce.
  static func attempts(for signIn: NetworkSignIn, serverInfo: [String: Any]) throws -> [Attempt] {
    func with(_ extra: [String: Any]) -> [String: Any] {
      extra.merging([Keys.uiOption: Keys.noUI]) { own, _ in own }
    }
    let guest = Attempt(options: with([Keys.useGuest: true]), connectedAs: .guest)
    switch signIn {
    case .automatic:
      let guestOnly = flag(serverInfo, Keys.guestOnly)
      var tries: [Attempt] = []
      if !guestOnly {
        tries.append(Attempt(options: with([:]), connectedAs: .account))
      }
      if let authInfo = serverInfo[Keys.authenticationInfo] as? [String: Any], !guestOnly {
        let options = with([Keys.useAuthenticationInfo: true, Keys.authenticationInfo: authInfo])
        tries.append(Attempt(options: options, connectedAs: .account))
      }
      if flag(serverInfo, Keys.supportsKerberos), !guestOnly {
        tries.append(Attempt(options: with([Keys.useKerberos: true]), connectedAs: .account))
      }
      if flag(serverInfo, Keys.supportsGuest) || flag(serverInfo, Keys.guestOnly) {
        tries.append(guest)
      }
      return tries
    case .guest:
      return [guest]
    case .user(let name, let password):
      let options = with([Keys.userName: name, Keys.password: password])
      return [Attempt(options: options, connectedAs: .user(name))]
    }
  }

  private static func flag(_ info: [String: Any], _ key: String) -> Bool {
    (info[key] as? Bool) ?? false
  }

  /// What the bar says when the system signed in by itself: the account the
  /// server saw, or "your Apple Account" for the record name the Apple
  /// Account goes by, which is no name a person reads.
  static func connectedAs(_ attempt: Attempt, user: String?) -> NetworkConnectedAs {
    guard attempt.connectedAs == .account, let user else { return attempt.connectedAs }
    return user.hasPrefix(appleAccountRecordPrefix) ? .appleAccount : .user(user)
  }

  static let appleAccountRecordPrefix = "com.apple.idms.appleid."

  /// A Mac's server says it can take a Mac's local Kerberos (LKDC), the way
  /// the system signs in with the Apple Account two Macs share.
  static func offersAppleAccount(_ serverInfo: [String: Any]) -> Bool {
    guard let hints = serverInfo[Keys.mechTypes] as? [String: Any] else { return false }
    switch hints[Keys.supportsLKDC] {
    case let flag as Bool: return flag
    case let text as String: return text.caseInsensitiveCompare("yes") == .orderedSame
    default: return false
    }
  }

  private static func serverInfo(of server: URL, scheme: String) throws -> [String: Any] {
    guard let plugin = Plugin(scheme: scheme) else {
      throw NetworkServerError.failed(status: ENOTSUP)
    }
    return try plugin.withSession { table, session in
      var serverInfo: Unmanaged<CFDictionary>?
      let status = table.getServerInfo(server as CFURL, session, nil, &serverInfo)
      let info = serverInfo?.takeRetainedValue() as? [String: Any] ?? [:]
      guard status == 0 else { throw NetworkServerError.failed(status: status) }
      return info
    }
  }

  /// A session that would not open, with the status it gave.
  struct OpenFailure: Error {
    let status: Int32
  }

  /// An open session: its shares and the account it was opened as.
  struct Session {
    let shares: [NetworkShare]
    let user: String?
  }

  /// Longer than any account name or address; a longer one is not shown.
  static let maxUserLength = 256

  /// The account a session's info names, if it is one worth showing.
  static func user(inSessionInfo info: [String: Any]) -> String? {
    guard let user = info[Keys.mountedByUser] as? String, !user.isEmpty,
      user.count <= maxUserLength, !(info[Keys.mountedByGuest] as? Bool ?? false)
    else { return nil }
    return user
  }

  /// One session with `options`: the shares, or the status it failed with.
  private static func open(_ server: URL, scheme: String, options: [String: Any]) throws
    -> Result<Session, OpenFailure>
  {
    guard let plugin = Plugin(scheme: scheme) else {
      throw NetworkServerError.failed(status: ENOTSUP)
    }
    return try plugin.withSession { table, session in
      var sessionInfo: Unmanaged<CFDictionary>?
      let openStatus = table.openSession(
        server as CFURL, session, options as CFDictionary, &sessionInfo)
      let info = sessionInfo?.takeRetainedValue() as? [String: Any] ?? [:]
      guard openStatus == 0 else { return .failure(OpenFailure(status: openStatus)) }
      var sharepoints: Unmanaged<CFDictionary>?
      let listStatus = table.enumerateShares(session, nil, &sharepoints)
      let listed = sharepoints?.takeRetainedValue() as? [String: [String: Any]] ?? [:]
      guard listStatus == 0 else { throw NetworkServerError.failed(status: listStatus) }
      return .success(
        Session(shares: NetworkShare.shares(from: listed), user: user(inSessionInfo: info)))
    }
  }

  /// The dictionary keys of NetFS.h (string values; the header's macros are not imported).
  enum Keys {
    static let supportsGuest = "SupportsGuest"
    static let supportsKerberos = "SupportsKerberos"
    static let guestOnly = "GuestOnly"
    static let uiOption = "UIOption"
    static let noUI = "NoUI"
    static let useGuest = "Guest"
    static let useKerberos = "Kerberos"
    static let authenticationInfo = "AuthenticationInfo"
    static let useAuthenticationInfo = "UseAuthenticationInfo"
    static let mountedByUser = "MountedByUser"
    static let mountedByGuest = "MountedByGuest"
    static let mechTypes = "MechTypesSupported"
    static let supportsLKDC = "SPNEGOServerSupportsLKDC"
    static let userName = "UserName"
    static let password = "Password"
  }

  /// `NetFSMountInterface_V1` (NetFSPlugin.h): IUnknown's three entries,
  /// then the plugin's, in the header's order. Unused slots stay raw pointers.
  struct MountInterface {
    var reserved: UnsafeMutableRawPointer?
    var queryInterface:
      @convention(c) (
        UnsafeMutableRawPointer?, CFUUIDBytes, UnsafeMutablePointer<UnsafeMutableRawPointer?>?
      ) -> Int32
    var addRef: @convention(c) (UnsafeMutableRawPointer?) -> UInt32
    var release: @convention(c) (UnsafeMutableRawPointer?) -> UInt32
    var createSessionRef: @convention(c) (UnsafeMutablePointer<UnsafeMutableRawPointer?>?) -> Int32
    var getServerInfo:
      @convention(c) (
        CFURL?, UnsafeMutableRawPointer?, CFDictionary?,
        UnsafeMutablePointer<Unmanaged<CFDictionary>?>?
      ) -> Int32
    var parseURL: UnsafeMutableRawPointer?
    var createURL: UnsafeMutableRawPointer?
    var openSession:
      @convention(c) (
        CFURL?, UnsafeMutableRawPointer?, CFDictionary?,
        UnsafeMutablePointer<Unmanaged<CFDictionary>?>?
      ) -> Int32
    var enumerateShares:
      @convention(c) (
        UnsafeMutableRawPointer?, CFDictionary?, UnsafeMutablePointer<Unmanaged<CFDictionary>?>?
      ) -> Int32
    var mount: UnsafeMutableRawPointer?
    var cancel: UnsafeMutableRawPointer?
    var closeSession: @convention(c) (UnsafeMutableRawPointer?) -> Int32
    var getMountInfo: UnsafeMutableRawPointer?
  }

  /// One instance of a system plugin, released when done.
  struct Plugin {
    let instance: UnsafeMutableRawPointer
    let table: MountInterface

    /// NetFS type 02FE7D14-4E91-481E-946C-CE233C798CC0, mount interface
    /// 8F34B6C4-F2E4-4ECD-8625-E5665811DE37 (NetFSPlugin.h).
    private static let typeID = CFUUIDGetConstantUUIDWithBytes(
      nil, 0x02, 0xFE, 0x7D, 0x14, 0x4E, 0x91, 0x48, 0x1E, 0x94, 0x6C, 0xCE, 0x23, 0x3C, 0x79, 0x8C,
      0xC0)
    private static let interfaceID = CFUUIDGetConstantUUIDWithBytes(
      nil, 0x8F, 0x34, 0xB6, 0xC4, 0xF2, 0xE4, 0x4E, 0xCD, 0x86, 0x25, 0xE5, 0x66, 0x58, 0x11, 0xDE,
      0x37)
    private static let folder = "/System/Library/Filesystems/NetFSPlugins"

    init?(scheme: String) {
      guard let typeID = Self.typeID, let interfaceID = Self.interfaceID else { return nil }
      let bundle = URL(fileURLWithPath: "\(Self.folder)/\(scheme).bundle", isDirectory: true)
      guard let plugin = CFPlugInCreate(nil, bundle as CFURL),
        let factories = CFPlugInFindFactoriesForPlugInTypeInPlugIn(typeID, plugin) as? [CFUUID],
        let factory = factories.first,
        let unknown = CFPlugInInstanceCreate(nil, factory, typeID)
      else { return nil }
      let unknownTable = unknown.assumingMemoryBound(to: UnsafeMutablePointer<MountInterface>.self)
      var found: UnsafeMutableRawPointer?
      let status = unknownTable.pointee.pointee.queryInterface(
        unknown, CFUUIDGetUUIDBytes(interfaceID), &found)
      _ = unknownTable.pointee.pointee.release(unknown)
      guard status == 0, let found else { return nil }
      instance = found
      table =
        found.assumingMemoryBound(to: UnsafeMutablePointer<MountInterface>.self).pointee
        .pointee
    }

    /// Runs `body` with a fresh session, closed and released afterwards.
    func withSession<T>(_ body: (MountInterface, UnsafeMutableRawPointer?) throws -> T) throws -> T
    {
      defer { _ = table.release(instance) }
      var session: UnsafeMutableRawPointer?
      let status = table.createSessionRef(&session)
      guard status == 0, session != nil else { throw NetworkServerError.failed(status: status) }
      defer { _ = table.closeSession(session) }
      return try body(table, session)
    }
  }
}
