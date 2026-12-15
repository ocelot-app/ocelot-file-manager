import Foundation
import Network
import Observation

/// "Nearby" servers for Connect to Server and the sidebar's Network: Bonjour
/// browse of the file-sharing service types macOS can mount through NetFS,
/// and of Screen Sharing (`_rfb._tcp`). Service names are not host
/// names, so a file URL uses the `<name>._smb._tcp.local` form that
/// smbfs/afpfs resolve themselves (the form the system's own mounter
/// produces). macOS asks for Local Network permission on first use; a
/// denial just leaves the list empty with a hint.
@MainActor
@Observable
final class BonjourBrowser {
  struct Server: Identifiable, Hashable {
    let name: String
    let serviceType: String
    let scheme: String
    /// The Mac also announces Screen Sharing under the same name.
    var sharesScreen = false
    var id: String { scheme + "://" + name }
    /// Only screen sharing, no files to mount.
    var isScreenOnly: Bool { scheme == ScreenSharing.scheme }
    var symbol: String {
      if isScreenOnly { return "display" }
      return scheme == "afp" ? "desktopcomputer" : "server.rack"
    }

    /// The share address to mount; nil for a Mac that only shares its screen.
    var url: URL? {
      guard !isScreenOnly else { return nil }
      return NetworkServer.serverURL(scheme: scheme, host: name + "." + serviceType + ".local")
    }
  }

  nonisolated static let smbType = "_smb._tcp"
  nonisolated static let afpType = "_afpovertcp._tcp"

  /// In order of preference: one machine shows once, by its first file service.
  nonisolated private static let services: [(type: String, scheme: String)] = [
    (smbType, "smb"),
    (afpType, "afp"),
    ("_nfs._tcp", "nfs"),
    (ScreenSharing.bonjourType, ScreenSharing.scheme),
  ]

  private(set) var servers: [Server] = []
  private(set) var isBrowsing = false
  private var browsers: [NWBrowser] = []
  /// Bumped by `start` and `stop`: a result queued by a browser that was
  /// cancelled since belongs to an earlier generation and is dropped.
  private var generation = 0
  private var found: [String: Set<Server>] = [:]
  /// Per service type: the four browsers fail and recover on their own, and
  /// one waiting browser (a type nobody announces) says nothing about the rest.
  private var failures: [String: String] = [:]
  private var ready: Set<String> = []

  /// The system refused Ocelot the screen-sharing type, so which computers
  /// share their screen is unknown: every one is offered Share Screen…, and
  /// the Screen Sharing app says so when one does not.
  var screensUnknown: Bool { failures[ScreenSharing.bonjourType] != nil }

  /// Shown only when browsing really cannot run: nothing found and no
  /// browser working (Local Network denied, no network).
  var problem: String? {
    Self.visibleProblem(failures: failures, ready: ready, foundAny: !servers.isEmpty)
  }

  nonisolated static func visibleProblem(
    failures: [String: String], ready: Set<String>, foundAny: Bool
  ) -> String? {
    guard !foundAny, ready.isEmpty else { return nil }
    return failures.keys.sorted().first.flatMap { failures[$0] }
  }

  // The owner (SidebarModel.retire) stops the browsers when its window goes;
  // a deinit cannot reach main-actor state to do it.
  func start() {
    guard browsers.isEmpty else { return }
    failures = [:]
    ready = []
    isBrowsing = true
    generation += 1
    let generation = generation
    for service in Self.services {
      let parameters = NWParameters.tcp
      parameters.includePeerToPeer = false
      let browser = NWBrowser(for: .bonjour(type: service.type, domain: nil), using: parameters)
      let type = service.type
      let scheme = service.scheme
      browser.browseResultsChangedHandler = { [weak self] results, _ in
        var set = Set<Server>()
        for result in results {
          if case .service(let name, _, _, _) = result.endpoint {
            set.insert(Server(name: name, serviceType: type, scheme: scheme))
          }
        }
        Task { @MainActor [weak self] in
          self?.update(type: type, with: set, generation: generation)
        }
      }
      browser.stateUpdateHandler = { [weak self] state in
        Task { @MainActor [weak self] in
          self?.handle(state: state, of: type, generation: generation)
        }
      }
      browser.start(queue: .main)
      browsers.append(browser)
    }
  }

  func stop() {
    for browser in browsers { browser.cancel() }
    browsers.removeAll()
    found = [:]
    servers = []
    ready = []
    isBrowsing = false
    generation += 1
  }

  private func update(type: String, with set: Set<Server>, generation: Int) {
    guard generation == self.generation else { return }
    found[type] = set
    servers = Self.merge(found.values.flatMap { $0 })
  }

  /// One row per machine (services of one Mac share its name): the
  /// preferred file service, marked when the same name shares its screen; a
  /// Mac that only shares its screen keeps its own row.
  nonisolated static func merge(_ announced: [Server]) -> [Server] {
    let rank = Dictionary(
      uniqueKeysWithValues: services.enumerated().map { index, service in (service.scheme, index) })
    var byName: [String: Server] = [:]
    for server in announced {
      guard let kept = byName[server.name] else {
        byName[server.name] = server
        continue
      }
      let better = (rank[server.scheme] ?? .max) < (rank[kept.scheme] ?? .max) ? server : kept
      byName[server.name] = better
    }
    let screens = Set(announced.filter(\.isScreenOnly).map(\.name))
    return byName.values
      .map { server in
        var row = server
        row.sharesScreen = screens.contains(server.name)
        return row
      }
      .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }

  private func handle(state: NWBrowser.State, of type: String, generation: Int) {
    guard generation == self.generation else { return }
    switch state {
    case .failed(let error), .waiting(let error):
      failures[type] = Self.describe(error)
      ready.remove(type)
    case .ready:
      failures[type] = nil
      ready.insert(type)
    case .cancelled:
      isBrowsing = false
    default:
      break
    }
  }

  private static func describe(_ error: NWError) -> String {
    switch error {
    case .dns(let code) where code == DNSServiceErrorType(kDNSServiceErr_PolicyDenied):
      return String(
        localized:
          "Local network access is off for Ocelot. Allow it under Privacy & Security ▸ Local Network."
      )
    default:
      return String(
        localized: "Can’t browse the local network right now (\(error.localizedDescription)).")
    }
  }
}
