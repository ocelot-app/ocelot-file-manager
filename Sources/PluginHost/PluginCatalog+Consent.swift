import Foundation

/// Consents (PLUGINS.md §4): a plugin runs only while its permissions and its
/// files are the ones the user turned it on with, and only a consent file
/// signed with Ocelot's key counts.
extension PluginCatalog {
  // MARK: The key

  /// Reads the signing key off the main actor: the Keychain may ask the user,
  /// and the app must not freeze meanwhile. Called once before the first scan;
  /// a catalog that skips it reads the key when first needed. Without a
  /// consent file there is nothing to check, and the Keychain is not asked.
  public func loadConsentKey() async {
    guard !consentKeyLoaded, consents.exists else { return }
    let source = consentKeySource
    let result = await Task.detached(priority: .userInitiated) {
      Result { try source.load() }
    }.value
    adopt(result)
  }

  private func adopt(_ result: Result<Data?, any Error>) {
    guard !consentKeyLoaded else { return }
    consentKeyLoaded = true
    switch result {
    case .success(let key):
      consentKey = key
    case .failure(let error):
      logCatalog(
        "error",
        "the key that signs plugin consents could not be read (\(error.localizedDescription)); plugins stay off"
      )
    }
  }

  private func keyForReading() -> Data? {
    if !consentKeyLoaded { adopt(Result { try consentKeySource.load() }) }
    return consentKey
  }

  /// Before a consent is written: reads the key, or makes one on the first
  /// consent ever, off the main actor. Until the user turns a plugin on,
  /// nothing touches the Keychain.
  func prepareKeyForWriting() async {
    guard consentKey == nil else { return }
    let source = consentKeySource
    let alreadyRead = consentKeyLoaded
    let result = await Task.detached(priority: .userInitiated) {
      Result { () throws -> Data in
        if !alreadyRead, let key = try source.load() { return key }
        return try source.create()
      }
    }.value
    // A failure is reported when the consent cannot be saved.
    guard consentKey == nil, case .success(let key) = result else { return }
    consentKey = key
    consentKeyLoaded = true
  }

  /// The fallback when `prepareKeyForWriting` did not run first.
  private func keyForWriting() throws -> Data {
    if let key = keyForReading() { return key }
    let key = try consentKeySource.create()
    consentKey = key
    return key
  }

  // MARK: The file

  /// A damaged or unsigned consent file leaves every plugin disabled (the
  /// user enables again); it can never enable one.
  func loadConsents() -> [String: PluginConsent] {
    guard consents.exists else { return [:] }
    do {
      return try consents.load(key: keyForReading())
    } catch PluginConsentStore.Problem.notSigned {
      logCatalog(
        "error",
        "\(PluginConsentStore.fileName) is not signed with this Mac's key; plugins stay disabled until enabled again"
      )
    } catch {
      logCatalog(
        "error",
        "\(PluginConsentStore.fileName) is damaged; plugins stay disabled until enabled again")
    }
    return [:]
  }

  func storeConsent(_ consent: PluginConsent?, for id: String) {
    // Nothing to withdraw: no file to rewrite, no key to ask for.
    if consent == nil, !consents.exists { return }
    var stored = loadConsents()
    stored[id] = consent
    save(stored)
  }

  /// `consent` for `id`, and none for the id spelled in another case: an
  /// install replaces every plugin with the same `idKey`, so a consent left
  /// under another spelling belongs to nothing that is installed.
  func storeConsent(_ consent: PluginConsent?, forEveryCaseOf id: String) {
    if consent == nil, !consents.exists { return }
    var stored = loadConsents().filter { Self.idKey($0.key) != Self.idKey(id) }
    stored[id] = consent
    save(stored)
  }

  private func save(_ stored: [String: PluginConsent]) {
    do {
      try consents.save(stored, key: keyForWriting())
    } catch {
      logCatalog(
        "error",
        "could not save \(PluginConsentStore.fileName): \(error.localizedDescription)")
    }
  }

  // MARK: The files

  /// The hash of the plugin's files as they are now, off the main actor.
  /// Never shared with a hash started earlier: that one may have read the
  /// files before they were swapped.
  func contentFingerprint(of plugin: PluginRecord) async -> Result<String, any Error> {
    let folder = plugin.folderURL
    let entry = plugin.manifest.entry
    return await Task.detached(priority: .userInitiated) {
      Result { try PluginContentFingerprint.compute(folder: folder, entry: entry) }
    }.value
  }

  /// The second half of turning a plugin on: the files as they are now
  /// become the consented ones.
  func recordConsent(for plugin: PluginRecord) async {
    let result = await contentFingerprint(of: plugin)
    await prepareKeyForWriting()
    guard !Task.isCancelled, isCurrent(plugin), plugin.isEnabled else { return }
    switch result {
    case .success(let content):
      plugin.consentedContent = content
      storeConsent(
        PluginConsent(permissions: plugin.manifest.permissionFingerprint, content: content),
        for: plugin.id)
    case .failure(let error):
      cannotCheck(plugin, error)
    }
  }

  /// After a scan: every plugin's files are hashed, so a changed plugin is
  /// off and an oversized one refused before anyone calls it.
  func checkContentInBackground() {
    for plugin in plugins where plugin.status == .ok {
      Task { [weak self] in _ = await self?.checkContent(of: plugin) }
    }
  }

  /// Before a runtime starts: true when the plugin may run its files.
  func checkContent(of plugin: PluginRecord) async -> Bool {
    await plugin.consentTask?.value
    guard plugin.runtime == nil else { return plugin.canRun }
    return await verifyFiles(of: plugin)
  }

  /// Hashes the files now and compares them with the consent; turns the
  /// plugin off when they differ. Also asked by a tier-B runtime before each
  /// worker start (`HostServices.confirmFiles`).
  func verifyFiles(of plugin: PluginRecord) async -> Bool {
    await plugin.consentTask?.value
    let result = await contentFingerprint(of: plugin)
    guard isCurrent(plugin), plugin.status == .ok else { return false }
    switch result {
    case .success(let content):
      guard plugin.isEnabled else { return false }
      if content == plugin.consentedContent { return true }
      filesChanged(plugin)
      return false
    case .failure(let error):
      cannotCheck(plugin, error)
      return false
    }
  }

  private func filesChanged(_ plugin: PluginRecord) {
    plugin.reset(enabled: false)
    plugin.reconsent = .filesChanged
    plugin.consentedContent = nil
    plugin.append(log: "its files changed since it was enabled — enable it again to consent")
    dropColumns(of: plugin)
    onChange?()
  }

  /// Over the limits, or an item that is not a file: refused until fixed.
  /// A read that failed for another reason only stops this start.
  private func cannotCheck(_ plugin: PluginRecord, _ error: any Error) {
    if let failure = error as? PluginInstaller.Failure {
      plugin.refuse(failure.localizedDescription)
      dropColumns(of: plugin)
      onChange?()
    } else {
      plugin.append(log: "could not read its files: \(error.localizedDescription)")
    }
  }

  /// A rescan replaces every record; an answer for an old one changes nothing.
  private func isCurrent(_ plugin: PluginRecord) -> Bool {
    plugins.contains { $0 === plugin }
  }

  /// Tests: returns once every consent being recorded is written.
  func consentsSettled() async {
    for plugin in plugins { await plugin.consentTask?.value }
  }
}
