import Foundation

/// Turns the background folder sizes on or off. The user's own choice in
/// Settings wins; while they made none, sizes run only with Full Disk Access:
/// without it every protected folder a walk reaches (Desktop, Documents,
/// other apps' containers) raises a macOS privacy question the user did not
/// ask for.
@MainActor
final class FolderSizeSwitch {
  private let sizes: FolderSizeService
  private let access: DiskAccessMonitor
  private let userChoice: () -> Bool?

  init(sizes: FolderSizeService, access: DiskAccessMonitor, userChoice: @escaping () -> Bool?) {
    self.sizes = sizes
    self.access = access
    self.userChoice = userChoice
  }

  static func isEnabled(userChoice: Bool?, hasFullDiskAccess: Bool?) -> Bool {
    if let userChoice { return userChoice }
    return hasFullDiskAccess == true
  }

  /// Applies the current choice and access; call when either changes.
  func update() {
    let choice = userChoice()
    sizes.waitsForDiskAccess = choice == nil && access.hasFullDiskAccess == false
    sizes.backgroundEnabled = Self.isEnabled(
      userChoice: choice, hasFullDiskAccess: access.hasFullDiskAccess)
  }
}
