import Foundation

/// Free space on the sidebar's capacity bars. It is read again only when it
/// may have moved: the app became active (another app wrote or deleted), or
/// a file operation here finished. No timer and no file-system events: the
/// space changes noticeably only now and then, and the bars may wait for it.
extension SidebarModel {
  /// Bursts (a batch of operations, switching apps back and forth) cost one
  /// read; reading important-usage space asks a system service, ~10 ms a disk.
  static let defaultCapacityInterval: Duration = .seconds(2)

  /// Reads the local volumes' capacity off the main actor, at most once per
  /// `capacityInterval`; a request during a read or the pause after it is
  /// answered by one more read when the pause ends.
  func refreshCapacities() {
    capacityRequested = true
    guard capacityTask == nil else { return }
    capacityTask = Task { [weak self] in
      while !Task.isCancelled, let volumes = self?.takeCapacityRequest() {
        guard let read = self?.readCapacity, let interval = self?.capacityInterval else { break }
        let fresh = await Task.detached(priority: .utility) { volumes.map(read) }.value
        self?.applyCapacities(fresh)
        try? await Task.sleep(for: interval)
      }
      self?.capacityTask = nil
    }
  }

  /// The volumes to read when a read was asked for, nil when none was.
  private func takeCapacityRequest() -> [StandardLocations.Volume]? {
    guard capacityRequested else { return nil }
    capacityRequested = false
    return volumeEntries.map(\.volume)
  }

  /// Only the numbers change: a volume list rebuilt meanwhile (a rename, a
  /// new disk) keeps its names, and a volume gone since is not brought back.
  private func applyCapacities(_ fresh: [StandardLocations.Volume]) {
    let byID = Dictionary(fresh.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let updated = volumeEntries.map { entry -> VolumeEntry in
      guard let current = byID[entry.id] else { return entry }
      return VolumeEntry(volume: entry.volume.withCapacity(of: current), node: entry.node)
    }
    guard updated.map(\.volume) != volumeEntries.map(\.volume) else { return }
    volumeEntries = updated
  }
}
