import Foundation

/// Eject / Disconnect (⌘E) for a mounted volume selected in the list
/// or in the sidebar tree. Volumes come from the sidebar's list, so deciding
/// whether an item is one touches no disk.
extension PaneModel {
  /// The selected item when it is the root of a volume that can be ejected.
  func ejectableVolume(for items: [FileItem]) -> StandardLocations.Volume? {
    guard items.count == 1, let item = items.first, item.link == nil else { return nil }
    return window?.sidebar?.ejectableVolume(at: item.url)
  }

  func eject(_ volume: StandardLocations.Volume) {
    let sidebar = window?.sidebar
    guard sidebar?.beginEjecting(volume) ?? true else { return }
    window?.leaveVolume(at: volume.url)
    sidebar?.releaseVolume(volume)
    Task {
      defer { sidebar?.endEjecting(volume) }
      do {
        try await WorkspaceService.eject(volume.url)
      } catch {
        alertMessage = await Self.ejectFailure(error, volume: volume)
      }
    }
  }

  /// What the alert says. A busy disk names the programs using it (what the
  /// user can act on); other errors keep the system's words.
  private static func ejectFailure(_ error: Error, volume: StandardLocations.Volume) async -> String
  {
    let name = NameDirection.isolated(volume.name)
    guard WorkspaceService.isVolumeBusy(error) else {
      let reason = (error as NSError).localizedDescription
      return volume.isNetwork
        ? String(localized: "Couldn’t disconnect “\(name)”: \(reason)")
        : String(localized: "Couldn’t eject “\(name)”: \(reason)")
    }
    let programs = await Task.detached(priority: .userInitiated) {
      WorkspaceService.programsUsing(volume.url)
    }.value
    guard !programs.isEmpty else {
      return volume.isNetwork
        ? String(
          localized:
            "Couldn’t disconnect “\(name)”: something is still using it. Close it and try again.")
        : String(
          localized:
            "Couldn’t eject “\(name)”: something is still using it (Spotlight indexing or a backup can). Close it, wait a moment and try again."
        )
    }
    let list = programs.joined(separator: ", ")
    return volume.isNetwork
      ? String(
        localized: "Couldn’t disconnect “\(name)”: it is in use by \(list). Close it and try again."
      )
      : String(
        localized: "Couldn’t eject “\(name)”: it is in use by \(list). Close it and try again.")
  }

  static func ejectTitle(for volume: StandardLocations.Volume) -> String {
    volume.isNetwork
      ? String(localized: "Disconnect “\(NameDirection.isolated(volume.name))”")
      : String(localized: "Eject “\(NameDirection.isolated(volume.name))”")
  }
}
