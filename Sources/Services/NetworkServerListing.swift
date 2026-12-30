import Foundation

/// The app's lister of a server's shares for `PlaceProvider`: the system's
/// network file plugin under the listing timeout, with the sign-in kept for
/// that server. A sign-in the server rejects is forgotten. What a server
/// listed is remembered: when it lets nothing be listed without a mounted
/// share (a Mac reached with the Apple Account), those shares are shown
/// instead of the sign-in form, and opening one mounts it.
enum NetworkServerListing {
  typealias List = @Sendable (URL, NetworkSignIn) throws -> NetFSShareLister.Listing

  static func lister(
    signIns: NetworkSignIns, memory: NetworkShareMemory,
    timeout: Duration = NetworkIO.listingTimeout,
    list: @escaping List = { try NetFSShareLister.shares(of: $0, signIn: $1) }
  ) -> PlaceProvider.ServerLister {
    { scheme, host in
      guard let server = NetworkServer.serverURL(scheme: scheme, host: host) else {
        throw NetworkServerError.failed(status: EINVAL)
      }
      let key = NetworkServer.signInKey(scheme: scheme, host: host)
      let signIn = signIns.signIn(scheme: scheme, host: host)
      do {
        let listing = try await NetworkIO.run(timeout: timeout, path: host) {
          try list(server, signIn)
        }
        signIns.noteConnected(listing.connectedAs, scheme: scheme, host: host)
        await memory.remember(listing.shares.map(\.name), of: key)
        return listing.shares.compactMap { $0.item(onServer: server) }
      } catch NetworkServerError.signInRequired(let guest, let refused, let canUseAppleAccount) {
        // A wrong password is forgotten; guest access the server turned
        // away is not tried again by itself, but a remembered password stays,
        // and so does the one of an account that has no right here.
        if let refused, NetworkStatus.isWrongPassword(refused) {
          signIns.forget(scheme: scheme, host: host)
        } else if signIn == .guest {
          signIns.clearChoice(scheme: scheme, host: host)
        }
        let remembered = refused != nil || signIn != .automatic ? [] : await memory.shares(of: key)
        guard !remembered.isEmpty else {
          throw NetworkServerError.signInRequired(
            guest: guest, refused: refused, canUseAppleAccount: canUseAppleAccount)
        }
        signIns.noteConnected(
          .notConnected(canUseAppleAccount: canUseAppleAccount), scheme: scheme, host: host)
        return remembered.compactMap {
          NetworkShare(name: $0, mountPath: nil).item(onServer: server)
        }
      }
    }
  }
}

extension NetworkSignIns {
  /// The app's sign-ins, remembered ones in the Keychain beside the servers' secrets.
  static let shared = NetworkSignIns(credentials: KeychainCredentialStore())
}

extension NetworkShareMemory {
  /// The app's remembered share names, in the user's database.
  static let shared = NetworkShareMemory(fileURL: FolderViewStore.defaultURL)
}
