import Foundation

/// Resolves a provider by URL scheme; URLs without a scheme are local files.
public struct ProviderRegistry: Sendable {
  private let providers: [String: any FileSystemProvider]

  public init(_ list: [any FileSystemProvider]) {
    var map: [String: any FileSystemProvider] = [:]
    for provider in list { map[provider.scheme] = provider }  // last one wins, no trap
    providers = map
  }

  public var schemes: [String] { providers.keys.sorted() }

  public func resolve(_ url: URL) -> (any FileSystemProvider)? {
    providers[url.scheme ?? "file"]
  }

  public func provider(forScheme scheme: String) -> (any FileSystemProvider)? {
    providers[scheme]
  }

  /// Throwing variant for call sites that cannot proceed without a provider.
  public func require(_ url: URL) throws -> any FileSystemProvider {
    guard let provider = resolve(url) else {
      throw FileSystemError.noProvider(scheme: url.scheme ?? "file")
    }
    return provider
  }
}
