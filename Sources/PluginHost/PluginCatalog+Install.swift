import Foundation

/// Install Plugin…: stage and check (`prepareInstall`), show the user what
/// was found, then put it in place (`confirmInstall`) or drop it
/// (`cancelInstall`). One install waits at a time.
extension PluginCatalog {
  public struct PendingInstall: Identifiable, Sendable {
    public let id = UUID()
    public let manifest: PluginManifest
    /// Versions of the installed plugins with this id (any case), replaced on confirm.
    public let replacedVersions: [String]
    /// A replaced plugin is on, with exactly these permissions: the new
    /// version starts enabled, as an update does.
    public let staysEnabled: Bool
    let staged: PluginInstaller.Staged
    let replacedFolders: [URL]
    /// The staged files' hash: what the user is shown is what they consent to.
    var content = ""
  }

  public enum InstallFailure: Error, LocalizedError {
    case invalid(String)
    case nothingPending

    public var errorDescription: String? {
      switch self {
      case .invalid(let reason):
        return String(localized: "The plugin cannot be installed: \(reason)")
      case .nothingPending:
        return String(localized: "There is no plugin waiting to be installed.")
      }
    }
  }

  /// Packages opened from outside the app wait here until Settings ▸ Plugins
  /// takes them, one install at a time, in the order they came.
  public func requestInstall(_ urls: [URL]) {
    installRequests.append(contentsOf: urls)
  }

  public func takeInstallRequest() -> URL? {
    installRequests.isEmpty ? nil : installRequests.removeFirst()
  }

  /// Copies or unpacks `source` into a hidden staging folder and checks it
  /// the way the scan checks a plugin. Throws a reason the user can read.
  public func prepareInstall(from source: URL) async throws -> PendingInstall {
    cancelInstall()
    let plugins = pluginsDirectory
    let staged = try await PluginInstaller.stage(source, in: plugins)
    do {
      var pending = try pending(for: staged)
      let root = staged.root
      let entry = pending.manifest.entry
      pending.content = try await Task.detached(priority: .userInitiated) {
        do {
          return try PluginContentFingerprint.compute(folder: root, entry: entry)
        } catch {
          throw InstallFailure.invalid(error.localizedDescription)
        }
      }.value
      pendingInstall = pending
      return pending
    } catch {
      await PluginInstaller.discardInBackground(staged.folder, in: plugins)
      throw error
    }
  }

  private func pending(for staged: PluginInstaller.Staged) throws -> PendingInstall {
    let manifest: PluginManifest
    do {
      manifest = try Self.readManifest(in: staged.root)
    } catch {
      throw InstallFailure.invalid((error as? ManifestProblem)?.reason ?? "\(error)")
    }
    if let reason = Self.validate(manifest, folder: staged.root, seen: []) {
      throw InstallFailure.invalid(reason)
    }
    let key = Self.idKey(manifest.id)
    let replaced = plugins.filter { Self.idKey($0.id) == key }
    // Only a consent the user gave to a plugin that is on now carries over,
    // under that plugin's own id: one left by a plugin removed by hand, or
    // filed under the id in another case, never turns an install on.
    let consents = loadConsents()
    let consented = replaced.contains { plugin in
      plugin.isEnabled && consents[plugin.id]?.permissions == manifest.permissionFingerprint
    }
    return PendingInstall(
      manifest: manifest, replacedVersions: replaced.map(\.manifest.version),
      staysEnabled: consented, staged: staged,
      replacedFolders: replaced.map(\.folderURL))
  }

  /// Puts the waiting plugin in place and rescans; returns where it went.
  @discardableResult
  public func confirmInstall() async throws -> URL {
    guard let pending = pendingInstall else { throw InstallFailure.nothingPending }
    pendingInstall = nil
    for plugin in plugins where pending.replacedFolders.contains(plugin.folderURL) {
      plugin.shutDownRuntime()
    }
    defer { reloadAll() }
    let target = try await PluginInstaller.commit(
      pending.staged, id: pending.manifest.id, replacing: pending.replacedFolders,
      in: pluginsDirectory)
    // The user saw the replacement, so an update that keeps the permissions
    // keeps the consent, for the new files. A consent left by a plugin
    // removed by hand must not enable a new one.
    let consent = PluginConsent(
      permissions: pending.manifest.permissionFingerprint, content: pending.content)
    storeConsent(pending.staysEnabled ? consent : nil, forEveryCaseOf: pending.manifest.id)
    return target
  }

  public func cancelInstall() {
    guard let pending = pendingInstall else { return }
    pendingInstall = nil
    let plugins = pluginsDirectory
    Task { await PluginInstaller.discardInBackground(pending.staged.folder, in: plugins) }
  }
}
