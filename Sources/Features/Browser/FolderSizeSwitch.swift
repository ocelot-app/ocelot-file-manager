import Foundation

/// Turns the background folder sizes on or off. They run only with Full Disk
/// Access: without it every protected folder a walk reaches (Desktop,
/// Documents, other apps' containers) raises a macOS privacy question the user
/// did not ask for. With it they are on unless the user turned them off; the
/// choice is kept while the access is missing and applies once it is there.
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
    hasFullDiskAccess == true && userChoice != false
  }

  /// Applies the current choice and access; call when either changes.
  func update() {
    let choice = userChoice()
    sizes.waitsForDiskAccess = choice != false && access.hasFullDiskAccess == false
    sizes.backgroundEnabled = Self.isEnabled(
      userChoice: choice, hasFullDiskAccess: access.hasFullDiskAccess)
  }
}
