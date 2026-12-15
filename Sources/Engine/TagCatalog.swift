import Foundation

/// Every tag name in use under a folder, asked of Spotlight: one query whose
/// value list carries each distinct `kMDItemUserTags` value — the index
/// aggregates, nothing walks the disk. Folders excluded from Spotlight
/// contribute nothing.
public enum TagCatalog {
  /// An index that does not answer (rebuilding, disabled) yields no names after this.
  public static let timeout: TimeInterval = 10
  /// More distinct tags than any sidebar can show; the rest are dropped.
  public static let maxNames = 500
  static let attribute = "kMDItemUserTags"

  public static func tagNames(in root: URL) async -> [String] {
    let gate = OneShotGate()
    let holder = QueryHolder()
    return await withCheckedContinuation { continuation in
      DispatchQueue.main.async {
        let query = NSMetadataQuery()
        query.predicate = NSPredicate(format: "%K LIKE %@", attribute, "*")
        query.searchScopes = [root]
        query.valueListAttributes = [attribute]
        holder.query = query
        holder.observer = NotificationCenter.default.addObserver(
          forName: .NSMetadataQueryDidFinishGathering,
          object: query, queue: .main
        ) { _ in
          let names = (query.valueLists[attribute] ?? []).compactMap { $0.value as? String }
          holder.finish()
          if gate.claim() { continuation.resume(returning: Array(names.prefix(maxNames))) }
        }
        if !query.start() {
          holder.finish()
          if gate.claim() { continuation.resume(returning: []) }
        }
      }
      DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
        holder.finish()
        if gate.claim() { continuation.resume(returning: []) }
      }
    }
  }

  /// Keeps the query alive until it answered or timed out; touched on the main queue only.
  private final class QueryHolder: @unchecked Sendable {
    var query: NSMetadataQuery?
    var observer: NSObjectProtocol?

    func finish() {
      query?.stop()
      if let observer { NotificationCenter.default.removeObserver(observer) }
      query = nil
      observer = nil
    }
  }
}
