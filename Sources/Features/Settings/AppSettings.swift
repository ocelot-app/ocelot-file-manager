import Foundation

/// User preferences (UserDefaults). Read at model creation; the Settings
/// window writes them. Keys are stable strings used by @AppStorage too.
enum AppSettings {
  enum StartupMode: String, CaseIterable, Codable {
    case restoreSession, home, custom
    var title: String {
      switch self {
      case .restoreSession: return String(localized: "Restore last session")
      case .home: return String(localized: "Home folder")
      case .custom: return String(localized: "Custom folder")
      }
    }
  }

  /// Icon / text / row size for list and sidebar.
  enum ListSize: String, CaseIterable, Codable {
    case small, medium, large
    var title: String {
      switch self {
      case .small: return String(localized: "Small")
      case .medium: return String(localized: "Medium")
      case .large: return String(localized: "Large")
      }
    }
    var rowHeight: CGFloat {
      switch self {
      case .small: return 20
      case .medium: return 24
      case .large: return 28
      }
    }
    var iconSize: CGFloat {
      switch self {
      case .small: return 16
      case .medium: return 20
      case .large: return 24
      }
    }
    var fontSize: CGFloat {
      switch self {
      case .small: return 13
      case .medium: return 14
      case .large: return 15
      }
    }
    var sidebarIconSize: CGFloat {
      switch self {
      case .small: return 16
      case .medium: return 18
      case .large: return 22
      }
    }
    var sidebarRowPadding: CGFloat {
      switch self {
      case .small: return 0
      case .medium: return 2
      case .large: return 4
      }
    }
  }

  enum Key {
    static let settingsTab = "settingsTab"
    static let listSize = "listSize"
    static let startupMode = "startupMode"
    static let customStartPath = "customStartPath"
    static let foldersFirst = "foldersFirst"
    static let showHidden = "showHiddenByDefault"
    /// Delete asks before moving items to the Trash (on unless turned off).
    static let confirmTrash = "confirmTrash"
    static let archivesInTree = "sidebarShowsArchives"
    /// Properties ▸ Permissions open (collapsed until the user opens it).
    static let permissionsExpanded = "propertiesPermissionsExpanded"
    /// File icons: system / mixed / by type.
    static let fileIcons = "fileIcons"
    /// Tags added from Properties lately, most recent first (suggestions).
    static let recentTags = "recentTags"
    /// The sidebar's roots in the user's order, comma-separated (SidebarLayout).
    static let sidebarOrder = "sidebarOrder"
    /// The roots the user hid, comma-separated; "applications" until changed.
    static let sidebarHidden = "sidebarHidden"
    /// iCloud Drive lists the apps' folders (Numbers, Pages…).
    static let cloudAppFolders = "cloudAppFolders"
    /// Recents = files opened within this many days.
    static let recentDays = "recentDays"
    /// Tags lists text tags as well as the colour ones.
    static let sidebarTextTags = "sidebarTextTags"
    /// Sidebar icons: coloured (pastel), accent colour or monochrome (SidebarPalette.Style).
    static let sidebarIconStyle = "sidebarIconStyle"
    /// Sidebar sections the user folded, by name, comma-separated (Tags starts folded).
    static let collapsedSidebarSections = "collapsedSidebarSections"
    /// The list measures the folders on screen by itself, given Full Disk
    /// Access. Unset until the user flips the switch, which counts as on.
    static let backgroundFolderSizes = "backgroundFolderSizes"
    /// "Don't show this again" in the welcome window (Help ▸ Welcome to Ocelot still opens it).
    static let welcomeHidden = "welcomeHidden"
    /// Changes saved into a file opened from a server go up without a question.
    static let uploadsServerChanges = "uploadsServerChanges"
  }

  /// The domain every setting lives in: the app's standard one. A test harness
  /// points it at a throw-away domain, so parallel test processes cannot see
  /// each other's toggles. Lock-protected: settings are read from background tasks.
  static var store: UserDefaults {
    get {
      storeLock.lock()
      defer { storeLock.unlock() }
      return currentStore
    }
    set {
      storeLock.lock()
      currentStore = newValue
      storeLock.unlock()
    }
  }
  private static let storeLock = NSLock()
  // Guarded by `storeLock`.
  nonisolated(unsafe) private static var currentStore = UserDefaults.standard
  private static var defaults: UserDefaults { store }

  static var listSize: ListSize {
    ListSize(rawValue: defaults.string(forKey: Key.listSize) ?? "") ?? .medium
  }
  static var startupMode: StartupMode {
    StartupMode(rawValue: defaults.string(forKey: Key.startupMode) ?? "") ?? .restoreSession
  }
  static var customStartPath: String { defaults.string(forKey: Key.customStartPath) ?? "" }
  /// Persisted: the Sort menu toggle writes it, new panes and Settings read it.
  static var foldersFirst: Bool {
    get { defaults.object(forKey: Key.foldersFirst) as? Bool ?? true }
    set { defaults.set(newValue, forKey: Key.foldersFirst) }
  }
  /// Sidebar tree lists archives as enterable nodes. Default on.
  static var archivesInTree: Bool {
    get { defaults.object(forKey: Key.archivesInTree) as? Bool ?? true }
    set { defaults.set(newValue, forKey: Key.archivesInTree) }
  }

  /// The user's own answer to "Calculate folder sizes in the background", or
  /// nil while they never gave one, which counts as on. `FolderSizeSwitch`
  /// applies it only with Full Disk Access. Off: sizes are calculated only for
  /// the folder shown in Properties.
  static var backgroundFolderSizes: Bool? {
    get { defaults.object(forKey: Key.backgroundFolderSizes) as? Bool }
    set { defaults.set(newValue, forKey: Key.backgroundFolderSizes) }
  }

  static var welcomeHidden: Bool {
    get { defaults.bool(forKey: Key.welcomeHidden) }
    set { defaults.set(newValue, forKey: Key.welcomeHidden) }
  }

  /// Off: the app asks before each upload of a file opened from a server.
  static var uploadsServerChanges: Bool {
    get { defaults.bool(forKey: Key.uploadsServerChanges) }
    set { defaults.set(newValue, forKey: Key.uploadsServerChanges) }
  }

  /// Which files get Ocelot's type icons instead of the system's.
  enum FileIconMode: String, CaseIterable {
    /// The icon the owning app provides (what the system shows).
    case system
    /// The default: type icons for developer files and types no app claims.
    case mixed
    /// Every file: a calm, uniform list.
    case byType

    var title: String {
      switch self {
      case .system: return String(localized: "System")
      case .mixed: return String(localized: "Mixed")
      case .byType: return String(localized: "By type")
      }
    }
  }

  static var fileIcons: FileIconMode {
    FileIconMode(rawValue: defaults.string(forKey: Key.fileIcons) ?? "") ?? .mixed
  }

  /// Recents period offered in Settings ▸ Sidebar.
  static let recentDayChoices = [7, 30, 90]

  static var recentDays: Int {
    let stored = defaults.integer(forKey: Key.recentDays)
    return recentDayChoices.contains(stored) ? stored : PlaceProvider.defaultRecentDays
  }

  static var cloudAppFolders: Bool { defaults.object(forKey: Key.cloudAppFolders) as? Bool ?? true }

  /// Properties ▸ Tags suggestions; kept short by TagEditing.maxRecent.

  static var recentTags: [String] {
    get {
      (defaults.stringArray(forKey: Key.recentTags) ?? []).prefix(TagEditing.maxRecent).map { $0 }
    }
    set { defaults.set(Array(newValue.prefix(TagEditing.maxRecent)), forKey: Key.recentTags) }
  }

  /// Persisted: the pane toggle (⌃⌘H) writes it, new panes and the next launch read it.
  static var showHidden: Bool {
    get { defaults.bool(forKey: Key.showHidden) }
    set { defaults.set(newValue, forKey: Key.showHidden) }
  }
  static var confirmTrash: Bool {
    get { defaults.object(forKey: Key.confirmTrash) as? Bool ?? true }
    set { defaults.set(newValue, forKey: Key.confirmTrash) }
  }
}
