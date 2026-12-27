import Foundation

/// What an alert says about a failed action, after "… failed:": for an
/// operation that stopped partway, the item it stopped at and why;
/// otherwise the error's own description.
@MainActor
enum ErrorText {
  static func message(for error: Error) -> String {
    if let archiveError = error as? ArchiveReadError { return message(for: archiveError) }
    if let shortfall = error as? SpaceShortfall { return shortfall.message }
    if case .noSpace(let shortfall)? = error as? ArchiveUpdateError { return shortfall.message }
    if let fileError = error as? FileOperationError {
      switch fileError {
      case .partialTrash(_, let failed, let reason),
        .partialCopy(_, let failed, let reason),
        .partialMove(_, let failed, let reason):
        return String(localized: "“\(NameDirection.isolated(failed.lastPathComponent))”: \(reason)")
      case .untrashable(_, let items) where !items.isEmpty:
        let name = items[0].lastPathComponent
        let reason = FileOperations.reason(for: fileError)
        return String(localized: "“\(NameDirection.isolated(name))”: \(reason)")
      default:
        return FileOperations.reason(for: fileError)
      }
    }
    return (error as NSError).localizedDescription
  }
}
