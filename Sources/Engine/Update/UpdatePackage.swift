import Foundation

/// The downloaded archive on disk: unpacking it, reading which app it holds,
/// and putting that app where the installed one is. All of it blocks, so
/// callers stay off the main actor.
public enum UpdatePackage {
  /// The archive is one app of some tens of megabytes; a healthy disk unpacks
  /// it in seconds.
  static let unpackTimeout: TimeInterval = 120
  /// macOS runs an app opened from a quarantined download at a path under this folder.
  private static let translocationMarker = "/AppTranslocation/"

  /// Unpacks `archive` into the new folder `folder` and returns the one app in it.
  public static func unpack(_ archive: URL, into folder: URL) throws -> URL {
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
      let result = try ToolRunner.run(
        "/usr/bin/ditto", arguments: ["-x", "-k", archive.path, folder.path],
        timeout: unpackTimeout)
      guard result.status == 0, !result.timedOut else {
        NSLog("Update: ditto failed (%d): %@", result.status, result.stderr)
        throw UpdateError.unpackFailed
      }
    } catch let error as UpdateError {
      throw error
    } catch {
      NSLog("Update: the archive could not be unpacked: %@", String(describing: error))
      throw UpdateError.unpackFailed
    }
    return try soleApp(in: folder)
  }

  /// The archive holds one real folder named `….app` and nothing else: a link
  /// in its place would make the installer replace the app with a pointer.
  private static func soleApp(in folder: URL) throws -> URL {
    let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
    guard
      let items = try? FileManager.default.contentsOfDirectory(
        at: folder, includingPropertiesForKeys: keys),
      items.count == 1, let app = items.first, app.pathExtension == "app",
      let values = try? app.resourceValues(forKeys: Set(keys)),
      values.isDirectory == true, values.isSymbolicLink != true
    else { throw UpdateError.archiveContentUnexpected }
    return app
  }

  /// The bundle id and version an app's Info.plist states.
  public static func identity(ofAppAt app: URL) throws -> (bundleID: String, version: AppVersion) {
    let plist = app.appendingPathComponent("Contents/Info.plist")
    guard let data = try? Data(contentsOf: plist),
      let object = try? PropertyListSerialization.propertyList(from: data, format: nil),
      let info = object as? [String: Any],
      let bundleID = info["CFBundleIdentifier"] as? String,
      let version = (info["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init)
    else { throw UpdateError.archiveContentUnexpected }
    return (bundleID, version)
  }

  /// Why the app at `app` cannot be replaced at all, if anything.
  public static func installBlocker(forAppAt app: URL) -> InstallBlocker? {
    if app.path.contains(translocationMarker) { return .translocated }
    if (try? app.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true {
      return .readOnlyVolume
    }
    return nil
  }

  /// Whether replacing the app needs an administrator: it belongs to another
  /// account, or its folder may not be changed by this one. Moving a folder
  /// elsewhere needs the right to change it and the folder it is in.
  public static func needsAdministrator(toReplaceAppAt app: URL) -> Bool {
    let parent = app.deletingLastPathComponent()
    return access(parent.path, W_OK) != 0 || access(app.path, W_OK) != 0
  }

  /// A new folder for the download, on the app's volume where possible. The
  /// system's own folder for replacements (TemporaryItems) is closed to
  /// programs other than its maker, and the administrator's shell is one of
  /// them: such an install gets a plain temporary folder instead.
  static func makeStagingFolder(forAppAt app: URL) throws -> URL {
    guard needsAdministrator(toReplaceAppAt: app) else {
      return try FileManager.default.url(
        for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
    }
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("ocelot-update-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    return folder
  }

  /// Puts `new` where `installed` is; what was installed ends up at `new`'s
  /// path. One atomic step where the volume can do it, so no moment exists
  /// with no app, or half of one, at the installed path. Both must be on one volume.
  public static func exchange(installed: URL, with new: URL) throws {
    if renamex_np(new.path, installed.path, UInt32(RENAME_SWAP)) == 0 { return }
    // A volume without atomic exchange: move the old app aside, the new one
    // in, and the old one back if that fails.
    guard errno == ENOTSUP || errno == EINVAL else { throw failure("exchange") }
    let aside = new.deletingLastPathComponent().appendingPathComponent(
      "previous-\(UUID().uuidString).app")
    guard rename(installed.path, aside.path) == 0 else { throw failure("move aside") }
    guard rename(new.path, installed.path) == 0 else {
      let reason = failure("move in")
      if rename(aside.path, installed.path) != 0 {
        NSLog("Update: the previous app could not be moved back from %@", aside.path)
      }
      throw reason
    }
  }

  private static func failure(_ step: String) -> UpdateError {
    let reason = String(cString: strerror(errno))
    NSLog("Update: %@ failed: %@", step, reason)
    return .installFailed(reason)
  }
}
