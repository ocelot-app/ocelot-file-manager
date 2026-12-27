import Foundation

extension UndoStack {
  /// Last to first: an inner folder was removed before the one around it. A
  /// folder made there since is the user's; the files go back into it, and
  /// Redo leaves it alone.
  static func remake(_ folders: [EmptiedFolder]) throws -> FileOp {
    var made: [CreatedRecord] = []
    for (index, folder) in folders.enumerated().reversed() {
      do {
        guard try !isFolderThere(folder.url) else { continue }
        try folder.remake()
        made.append(.of(folder.url))
      } catch {
        let why = failure(error, at: folder.url)
        let untried = Array(folders[..<(why.retry ? index + 1 : index)])
        throw UndoError.partial(
          inverse: made.isEmpty ? nil : .remadeFolders(made.reversed()),
          remaining: untried.isEmpty ? nil : .emptiedFolders(untried),
          failed: folder.url, reason: why.reason)
      }
    }
    return .remadeFolders(made.reversed())
  }

  private static func isFolderThere(_ url: URL) throws -> Bool {
    guard let entry = FSIdentity.Fingerprint.of(url) else { return false }
    guard entry.isDirectory else { throw CocoaError(.fileWriteFileExists) }
    return true
  }

  /// Redo of the merge, whose files have left again: in the order of the
  /// merge, since an inner folder must go before the one around it. A folder
  /// that holds something else by now, or is not the one Undo made, stays.
  static func removeAgain(_ made: [CreatedRecord], using operations: FileOperations) throws
    -> FileOp
  {
    var removed: [EmptiedFolder] = []
    for (index, record) in made.enumerated() {
      guard refusal(record.fingerprint, at: record.url) == nil,
        let folder = EmptiedFolder(remembering: record.url)
      else { continue }
      do {
        if try operations.remove(folder) { removed.append(folder) }
      } catch {
        let why = failure(error, at: record.url)
        let untried = Array(made[(why.retry ? index : index + 1)...])
        throw UndoError.partial(
          inverse: removed.isEmpty ? nil : .emptiedFolders(removed),
          remaining: untried.isEmpty ? nil : .remadeFolders(untried),
          failed: record.url, reason: why.reason)
      }
    }
    return .emptiedFolders(removed)
  }
}
