import Foundation
import Observation
import SwiftUI

/// The saved servers: the list the sidebar shows, the providers
/// the registry resolves and the credentials each client signs in with
/// (the undo bridge is RemoteOperationsBridge).
@MainActor
@Observable
final class RemoteServers {
  private(set) var servers: [RemoteServer] = []
  /// A failure the user must learn about (the database would not open, a
  /// server could not be removed); the app shows it as a warning in a window.
  @ObservationIgnored var onFailure: ((String) -> Void)?
  @ObservationIgnored let credentials: any CredentialStore
  @ObservationIgnored private let databaseURL: URL?
  @ObservationIgnored private var opening: Task<RemoteServerStore?, Never>?
  @ObservationIgnored let webdavClients = WebDAVClients()
  @ObservationIgnored let s3Clients = S3Clients()
  @ObservationIgnored private let sessionConfiguration: @Sendable () -> URLSessionConfiguration
  /// Clients are rebuilt when a server or its password changes.
  @ObservationIgnored private let clientCache = ClientCache()

  init(
    databaseURL: URL?, credentials: any CredentialStore,
    sessionConfiguration: @escaping @Sendable () -> URLSessionConfiguration = { .ephemeral }
  ) {
    self.databaseURL = databaseURL
    self.credentials = credentials
    self.sessionConfiguration = sessionConfiguration
    installResolvers()
  }

  /// The providers the registry gets: WebDAV over https and http, S3.
  var providers: [any FileSystemProvider] {
    [
      WebDAVProvider(scheme: WebDAVProvider.scheme, clients: webdavClients),
      WebDAVProvider(scheme: WebDAVProvider.insecureScheme, clients: webdavClients),
      S3Provider(clients: s3Clients),
    ]
  }

  // MARK: Store

  private func store() async throws -> RemoteServerStore {
    if opening == nil {
      let databaseURL = databaseURL
      opening = Task.detached(priority: .userInitiated) {
        guard let databaseURL else { return nil }
        do {
          return try RemoteServerStore(fileURL: databaseURL)
        } catch {
          NSLog("RemoteServers: saved servers unavailable: %@", String(describing: error))
          return nil
        }
      }
    }
    guard let store = await opening?.value else {
      opening = nil  // the next call tries again instead of failing for the rest of the run
      throw Failure.unavailable
    }
    return store
  }

  enum Failure: Error, LocalizedError, Equatable {
    case unavailable
    /// Two S3 servers would share a pane address (`s3://<slug>/`): operations
    /// on one would reach the other.
    case nameTaken(String)
    var errorDescription: String? {
      switch self {
      case .unavailable:
        return String(localized: "The saved servers database could not be opened.")
      case .nameTaken(let name):
        return String(
          localized:
            "Another S3 server is already called “\(NameDirection.isolated(name))”. Names must differ in their letters and digits."
        )
      }
    }
  }

  func load() async {
    do {
      servers = try await store().all()
      syncResolvers()
      relabelSecrets()
    } catch {
      onFailure?(ErrorText.message(for: error))
    }
  }

  /// Secrets saved before they had labels (or under an older name) get the
  /// current ones; up-to-date items are not written.
  private func relabelSecrets() {
    let credentials = credentials
    let labels = servers.map { ($0.id, CredentialLabel(server: $0)) }
    Task.detached(priority: .utility) {
      for (id, label) in labels {
        do {
          try credentials.relabel(id, label: label)
        } catch {
          NSLog("RemoteServers: could not relabel a saved secret: %@", String(describing: error))
        }
      }
    }
  }

  /// Saves the server and its secret; an existing id is updated in place.
  /// No new secret keeps the stored one, under the server's current label.
  /// The row goes first: a secret is never stored for a server that is not
  /// saved, and a new server whose secret the Keychain refuses is taken out again.
  func save(_ server: RemoteServer, secret: String?) async throws {
    if server.kind == .s3,
      let taken = servers.first(where: {
        $0.id != server.id && $0.kind == .s3 && $0.slug == server.slug
      })
    {
      throw Failure.nameTaken(taken.displayName)
    }
    let credentials = credentials
    let id = server.id
    let label = CredentialLabel(server: server)
    let isNew = !servers.contains { $0.id == id }
    try await store().save(server)
    do {
      try await Task.detached(priority: .userInitiated) {
        if let secret {
          try credentials.setSecret(secret, for: id, label: label)
        } else {
          try credentials.relabel(id, label: label)
        }
      }.value
    } catch {
      if isNew { try? await store().remove(id) }
      throw error
    }
    if let index = servers.firstIndex(where: { $0.id == server.id }) {
      servers[index] = server
    } else {
      servers.append(server)
    }
    syncResolvers()
  }

  /// The row first: a server that stays listed keeps its password. A secret
  /// the Keychain will not delete is reported, not left behind unnoticed.
  func remove(_ server: RemoteServer) async {
    do {
      try await store().remove(server.id)
      servers.removeAll { $0.id == server.id }
      syncResolvers()
    } catch {
      onFailure?(
        String(
          localized:
            "“\(NameDirection.isolated(server.name))” could not be removed: \(ErrorText.message(for: error))"
        ))
      return
    }
    let credentials = credentials
    let id = server.id
    do {
      try await Task.detached(priority: .userInitiated) { try credentials.removeSecret(for: id) }
        .value
    } catch {
      onFailure?(
        String(
          localized:
            "“\(NameDirection.isolated(server.name))” was removed, but its password stays in the Keychain: \(ErrorText.message(for: error))"
        ))
    }
  }

  func server(holding url: URL) -> RemoteServer? {
    servers.first { $0.holds(url) }
  }

  // MARK: Clients

  /// Resolvers run on the provider's thread: they read the server list
  /// through the cache, never the main actor.
  private func installResolvers() {
    let cache = clientCache
    let credentials = credentials
    let configuration = sessionConfiguration
    webdavClients.install { url in
      let server = try cache.server(holding: url)
      guard server.kind == .webdav else { throw RemoteError.noServer(RemoteURL.host(of: url)) }
      if url.scheme == WebDAVProvider.insecureScheme, !server.allowsInsecure {
        throw RemoteError.insecureRefused(RemoteURL.host(of: url))
      }
      return try cache.webdav(for: server) {
        WebDAVClient(
          host: RemoteURL.host(of: url), user: server.user,
          password: try credentials.secret(for: server.id) ?? "",
          configuration: configuration())
      }
    } isRoot: { url in
      guard let root = (try? cache.server(holding: url))?.rootURL else {
        return RemoteURL.isRoot(url)
      }
      return WebDAVClient.normalizedPath(url.path) == WebDAVClient.normalizedPath(root.path)
    }
    s3Clients.install { url in
      let server = try cache.server(holding: url)
      guard server.kind == .s3 else { throw RemoteError.noServer(RemoteURL.host(of: url)) }
      let client = try cache.s3(for: server) {
        guard let endpoint = Self.endpoint(of: server) else {
          throw RemoteError.malformedResponse("endpoint")
        }
        if endpoint.scheme == "http", !server.allowsInsecure {
          throw RemoteError.insecureRefused(endpoint.host ?? server.address)
        }
        let secret = try credentials.secret(for: server.id) ?? ""
        return S3Client(
          endpoint: endpoint,
          credentials: SigV4.Credentials(
            accessKey: server.user, secretKey: secret, region: Self.region(of: server)),
          virtualHosted: server.address.isEmpty, configuration: configuration())
      }
      return S3Clients.Resolved(
        client: client, fixedBucket: server.bucket.isEmpty ? nil : server.bucket)
    }
  }

  /// The region S3 assumes when none is given; services that copy its API
  /// accept it too.
  nonisolated static let defaultS3Region = "us-east-1"

  nonisolated static func region(of server: RemoteServer) -> String {
    server.region.isEmpty ? defaultS3Region : server.region
  }

  nonisolated static func endpoint(of server: RemoteServer) -> URL? {
    server.address.isEmpty
      ? S3Client.standardEndpoint(region: region(of: server)) : URL(string: server.address)
  }

  /// The server list as the resolvers see it, plus the clients built so far.
  final class ClientCache: @unchecked Sendable {
    private let lock = NSLock()
    // Guarded by `lock`.
    private var servers: [RemoteServer] = []
    private var webdav: [UUID: WebDAVClient] = [:]
    private var s3: [UUID: S3Client] = [:]
    /// Bumped by every `update`: clients built from an older list are not cached.
    private var generation = 0

    func update(_ servers: [RemoteServer]) {
      lock.lock()
      defer { lock.unlock() }
      self.servers = servers
      webdav = [:]
      s3 = [:]
      generation &+= 1
    }

    func server(holding url: URL) throws -> RemoteServer {
      lock.lock()
      defer { lock.unlock() }
      guard let server = servers.first(where: { $0.holds(url) }) else {
        throw RemoteError.noServer(RemoteURL.host(of: url))
      }
      return server
    }

    /// `make` reads the Keychain, which may wait on a prompt: it runs outside
    /// the lock, so other servers' calls never queue behind it. A client built
    /// while the list changed (`generation` moved) is used once, not kept.
    func webdav(for server: RemoteServer, make: () throws -> WebDAVClient) throws -> WebDAVClient {
      let (cached, generation) = locked { (webdav[server.id], self.generation) }
      if let cached { return cached }
      let client = try make()
      return locked {
        if let raced = webdav[server.id] { return raced }
        if generation == self.generation { webdav[server.id] = client }
        return client
      }
    }

    func s3(for server: RemoteServer, make: () throws -> S3Client) throws -> S3Client {
      let (cached, generation) = locked { (s3[server.id], self.generation) }
      if let cached { return cached }
      let client = try make()
      return locked {
        if let raced = s3[server.id] { return raced }
        if generation == self.generation { s3[server.id] = client }
        return client
      }
    }

    private func locked<T>(_ body: () -> T) -> T {
      lock.lock()
      defer { lock.unlock() }
      return body()
    }
  }

  /// Every change to `servers` reaches the resolvers' cache.
  func syncResolvers() { clientCache.update(servers) }
}
