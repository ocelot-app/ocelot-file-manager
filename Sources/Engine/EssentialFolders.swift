import Foundation

/// Folders the system and the user's account stand on: the root of every
/// volume, the startup disk's top-level folders, the home folder and the
/// folders macOS creates in it. Deleting, moving or renaming one takes a
/// whole disk, the system or the account's documents with it, so file
/// operations refuse them, as the system file manager does. What is inside
/// them stays ordinary.
///
/// Home's folders are recognised by their path: reading anything of
/// ~/Documents and its neighbours, even their attributes, makes macOS ask for
/// access (`ProtectedFolders`). The home folder itself, the system's folders
/// and volume roots are compared by `lstat` identity, like `TrashFolders`: a
/// link pointing at one is only a link and may go.
///
/// The startup disk's data volume shows every firmlinked folder twice:
/// `/Users/…` is also `/System/Volumes/Data/Users/…`, and `realpath` keeps
/// either spelling. Paths are compared in the short one, or home's folders
/// would be ordinary under the long one.
public enum EssentialFolders {
  /// What makes a folder essential; each gives the user a different reason.
  public enum Kind: Sendable, Equatable {
    /// The root of a volume: a whole disk, a disk image or a network share.
    case volume
    /// A folder the system or the account needs.
    case system
  }

  /// Why `url` is essential, nil for an ordinary item.
  public static func kind(of url: URL) -> Kind? {
    kinds(of: [url]).first?.kind
  }

  /// The essential items among `urls`, in order, with their kind. The
  /// system's folders are looked up once for the whole list.
  static func kinds(of urls: [URL]) -> [(url: URL, kind: Kind)] {
    let local = urls.filter(\.isFileURL)
    guard !local.isEmpty else { return [] }
    let home = realPath(testHome ?? StandardLocations.home)
    var system = Set(systemFolders().compactMap(Identity.init))
    // Home itself is read only by `lstat`, which asks macOS for no access.
    if let homeIdentity = Identity(FSIdentity.Fingerprint.of(URL(fileURLWithPath: home))) {
      system.insert(homeIdentity)
    }
    return local.compactMap { url in
      let holder = URL(fileURLWithPath: realPath(url.deletingLastPathComponent()))
      let shortHolder = firmlinked(holder.path)
      if isHomeFolder(url.lastPathComponent, in: shortHolder, home: home) {
        return (url, .system)
      }
      guard let item = FSIdentity.Fingerprint.of(url), item.isDirectory else { return nil }
      // The system's folders first: on the startup disk several of them are
      // where the data volume begins, and they are the system's, not a disk.
      if let identity = Identity(item), system.contains(identity) { return (url, .system) }
      if isVolumeRoot(item, holder: holder) { return (url, .volume) }
      return nil
    }
  }

  /// The same judgement from a listing, without touching the disk, for the
  /// main actor, which must not wait on a file system: the refusal shows at
  /// once, before any question. A link is never essential; a folder directly
  /// in /Volumes is taken for a volume's root. File operations check again,
  /// by identity, before anything changes.
  public static func listedRefusal(of items: [(url: URL, isLink: Bool)]) -> FileOperationError? {
    let home = folded((testHome ?? StandardLocations.home).path)
    for item in items where item.url.isFileURL && !item.isLink {
      let spelled = folded(item.url.path)
      let spelledParent = (spelled as NSString).deletingLastPathComponent
      if spelled == "/" || spelledParent == "/volumes" {
        return .essentialFolder(item.url, .volume)
      }
      let path = firmlinked(spelled)
      let parent = (path as NSString).deletingLastPathComponent
      let name = (path as NSString).lastPathComponent
      if isListedTrash(path, home: home) { return .trashFolder(item.url) }
      if listedSystemPaths.contains(path) || path == home
        || (parent == home && homeFolders.contains(name))
        || (parent == home + "/library" && libraryFolders.contains(name))
      {
        return .essentialFolder(item.url, .system)
      }
    }
    return nil
  }

  /// `~/.Trash`, a volume's `.Trashes` or a per-user folder in it, by path
  /// (`TrashFolders` checks again by identity before anything changes).
  private static func isListedTrash(_ path: String, home: String) -> Bool {
    let parent = (path as NSString).deletingLastPathComponent
    let name = (path as NSString).lastPathComponent
    if name == ".trash" { return parent == home }
    let trashes = name == ".trashes" ? path : parent
    guard (trashes as NSString).lastPathComponent == ".trashes" else { return false }
    let volume = (trashes as NSString).deletingLastPathComponent
    return volume == "/" || (volume as NSString).deletingLastPathComponent == "/volumes"
  }

  /// `systemPaths` as a listing spells them: the folders, not the links to them.
  private static let listedSystemPaths: Set<String> = Set(
    systemPaths.filter { !["/tmp", "/etc", "/var"].contains($0) }.map(folded)
      + ["/private/tmp", "/private/etc", "/private/var"])

  /// One spelling per name: APFS finds a name without case and in either
  /// Unicode form.
  private static func folded(_ text: String) -> String {
    text.precomposedStringWithCanonicalMapping.lowercased()
  }

  /// Where the startup disk's data volume is mounted; its folders are also
  /// reachable without this prefix.
  private static let dataVolume = "/System/Volumes/Data"

  /// `path` without the data volume's prefix, in the spelling the rest of
  /// the system uses: `/System/Volumes/Data/Users/x` is `/Users/x`. Takes a
  /// path as `realpath` or `folded` spells it.
  private static func firmlinked(_ path: String) -> String {
    for prefix in [dataVolume, folded(dataVolume)] {
      if path == prefix { return "/" }
      if path.hasPrefix(prefix + "/") { return String(path.dropFirst(prefix.count)) }
    }
    return path
  }

  /// A test's stand-in for the home folder; production never sets it.
  /// Lock-protected because file operations run on background tasks.
  public static var testHome: URL? {
    get {
      lock.lock()
      defer { lock.unlock() }
      return storedTestHome
    }
    set {
      lock.lock()
      storedTestHome = newValue
      lock.unlock()
    }
  }
  private static let lock = NSLock()
  nonisolated(unsafe) private static var storedTestHome: URL?

  /// Top-level folders of the startup disk, and Utilities, which macOS keeps
  /// in /Applications where an administrator may write. `/tmp`, `/etc` and
  /// `/var` are links into `/private`; their targets are what is refused.
  private static let systemPaths = [
    "/Applications", "/Applications/Utilities", "/Library", "/System", "/Users", "/Volumes", "/bin",
    "/cores", "/dev",
    "/opt", "/private", "/sbin", "/usr", "/tmp", "/etc", "/var",
  ]

  /// The folders macOS creates in every home folder; Applications holds
  /// the web apps and other apps installed for this user alone.
  private static let homeFolders: Set<String> = [
    "applications", "desktop", "documents", "downloads", "library", "movies", "music",
    "pictures", "public",
  ]

  /// The folders macOS keeps directly in ~/Library: the keychains, every
  /// app's settings and data, mail, messages, iCloud Drive and the cloud
  /// services. Without one of them passwords, mail or sync break. What is
  /// inside stays ordinary (an uninstalled app's leftovers can go), and so
  /// do the folders apps make there themselves.
  private static let libraryFolders: Set<String> = [
    "accounts", "application scripts", "application support", "autosave information", "caches",
    "calendars", "cloudstorage", "containers", "cookies", "daemon containers", "fonts",
    "group containers", "httpstorages", "keychains", "launchagents", "logs", "mail", "messages",
    "mobile documents", "preferences", "safari", "saved application state", "shortcuts",
    "webkit",
  ]

  private static func systemFolders() -> [FSIdentity.Fingerprint] {
    systemPaths.compactMap { path in
      FSIdentity.Fingerprint.of(URL(fileURLWithPath: realPath(URL(fileURLWithPath: path))))
    }
  }

  /// The path with every link resolved. `resolvingSymlinksInPath` would keep
  /// `/var` for `/private/var`, which is a link; a path that does not exist
  /// is kept as given.
  private static func realPath(_ url: URL) -> String {
    url.withUnsafeFileSystemRepresentation { path in
      guard let path, let resolved = realpath(path, nil) else { return url.path }
      defer { free(resolved) }
      return String(cString: resolved)
    }
  }

  /// Home itself, one of its standard folders or one macOS keeps in its
  /// Library. Names compare without
  /// case and in one Unicode form: APFS finds ~/documents as ~/Documents.
  private static func isHomeFolder(_ name: String, in holder: String, home: String) -> Bool {
    let path = holder == "/" ? "/" + name : holder + "/" + name
    if folded(path) == folded(home) { return true }
    if folded(holder) == folded(home + "/Library") { return libraryFolders.contains(folded(name)) }
    guard folded(holder) == folded(home) else { return false }
    return homeFolders.contains(folded(name))
  }

  /// A folder where another volume begins: its device differs from the
  /// folder holding it, or it is `/` itself.
  private static func isVolumeRoot(_ item: FSIdentity.Fingerprint, holder: URL) -> Bool {
    if let root = FSIdentity.Fingerprint.of(URL(fileURLWithPath: "/")),
      item.device == root.device, item.inode == root.inode
    {
      return true
    }
    guard let parent = FSIdentity.Fingerprint.of(holder) else { return false }
    return parent.device != item.device
  }

  /// Device and inode: the item itself, whatever its size or date.
  private struct Identity: Hashable {
    let device: UInt64
    let inode: UInt64

    init?(_ fingerprint: FSIdentity.Fingerprint?) {
      guard let fingerprint else { return nil }
      device = fingerprint.device
      inode = fingerprint.inode
    }
  }

  /// What keeps the first of `urls` in place, nil when all may go:
  /// `trashFolder` for a Trash folder, else `essentialFolder`.
  public static func refusal(of urls: [URL]) -> FileOperationError? {
    if let trash = urls.first(where: TrashFolders.contains) { return .trashFolder(trash) }
    guard let first = kinds(of: urls).first else { return nil }
    return .essentialFolder(first.url, first.kind)
  }

  /// Throws `refusal(of:)` before anything is changed.
  static func refuse(_ urls: [URL]) throws {
    if let refusal = refusal(of: urls) { throw refusal }
  }
}
