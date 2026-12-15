import Foundation

/// One line of the preview: the item, the name the rules give it, and why
/// that name cannot be used (nil: it can).
public struct BatchRenameRow: Hashable, Sendable {
  public let item: BatchRenameItem
  public let newName: String
  public let issue: BatchRenameIssue?

  /// Swift compares Unicode forms as equal, as the volume does: a name that
  /// differs only in its form is no rename.
  public var isChanged: Bool { newName != item.name }
}

/// One rename of the run: the row's item, from wherever it is at that point,
/// gets `name` in its folder.
public struct BatchRenameStep: Hashable, Sendable {
  public let row: Int
  public let name: String
  /// The visible stop-over a swap or a cycle needs (`<old>.ocelot-renaming`).
  public let isTemporary: Bool
}

/// What the preview shows and what the run carries out.
public struct BatchRenamePlan: Hashable, Sendable {
  public let rows: [BatchRenameRow]
  /// The rule cannot be used (an invalid regular expression, too many items).
  public let ruleError: BatchRenameRuleError?
  /// The renames in order, grouped so that a cancel between groups never
  /// leaves a temporary name behind. Empty while any row has an issue.
  public let groups: [[BatchRenameStep]]

  public var issueCount: Int { rows.lazy.filter { $0.issue != nil }.count }
  public var changedCount: Int { rows.lazy.filter(\.isChanged).count }
  public var canRun: Bool { ruleError == nil && !groups.isEmpty }
}

/// Pure planning of a batch rename: no file system access. The folders'
/// names and case rules come in from `BatchRenameFolders`.
public enum BatchRenamePlanner {
  /// The most items one sheet takes: a preview the user can still check.
  public static let maxItems = 10_000
  /// Keeps `start + index` far from overflowing and the counter readable.
  public static let maxStartNumber = 999_999_999

  /// - Parameters:
  ///   - items: in the order they are numbered (the pane's listing order).
  ///   - rules: applied in order to each name without its extension.
  ///   - folders: by `BatchRenameItem.parentPath`; a missing one counts as `.unknown`.
  ///   - date: what Name and Date writes, the same for every item.
  ///   - keepingNames: items left as they are (locked ones the user chose to
  ///     skip); they keep their place in the numbering.
  public static func plan(
    _ items: [BatchRenameItem], rules: [BatchRenameRule],
    folders: [String: BatchRenameFolder], date: Date, keepingNames: Set<URL> = []
  ) -> BatchRenamePlan {
    guard items.count <= maxItems else {
      return BatchRenamePlan(
        rows: [], ruleError: BatchRenameRuleError(message: tooManyItemsMessage), groups: [])
    }
    let compiled: [CompiledRenameRule]
    do {
      compiled = try rules.map(CompiledRenameRule.init)
    } catch let error as BatchRenameRuleError {
      return unchanged(items, error: error)
    } catch {
      return unchanged(items, error: BatchRenameRuleError(message: "\(error)"))
    }
    let dateText = dateFormatter().string(from: date)
    var names: BatchRenameFolderPlan.Names = items.enumerated().map { index, item in
      keepingNames.contains(item.url)
        ? (name: item.name, stem: item.splitName.stem)
        : newName(for: item, rules: compiled, index: index, date: dateText)
    }
    var rows = Array(repeating: BatchRenameRow?.none, count: items.count)
    var plans: [(depth: Int, first: Int, plan: BatchRenameFolderPlan)] = []
    for (parent, indices) in Dictionary(grouping: items.indices, by: { items[$0].parentPath }) {
      let sorted = indices.sorted()
      let folder = BatchRenameFolderPlan(
        items: items, indices: sorted, folder: folders[parent] ?? .unknown)
      if compiled.contains(where: \.numbersDuplicates) {
        folder.numberDuplicates(&names)
      }
      for (index, row) in folder.rows(names: names) { rows[index] = row }
      plans.append((parent.split(separator: "/").count, sorted.first ?? 0, folder))
    }
    let finished = rows.compactMap { $0 }
    // The order of renames assumes unique new names: planned only when every row is clean.
    guard finished.allSatisfy({ $0.issue == nil }) else {
      return BatchRenamePlan(rows: finished, ruleError: nil, groups: [])
    }
    // Deepest folders first: a renamed folder would move the items inside it
    // away from the paths their own steps start at. Then in batch order.
    let ordered = plans.sorted { ($0.depth, $1.first) > ($1.depth, $0.first) }
    let groups = ordered.flatMap { $0.plan.steps(names: names) }
    return BatchRenamePlan(rows: finished, ruleError: nil, groups: groups)
  }

  static var tooManyItemsMessage: String {
    String(localized: "Batch Rename takes at most \(maxItems) items at a time.")
  }

  private static func unchanged(_ items: [BatchRenameItem], error: BatchRenameRuleError)
    -> BatchRenamePlan
  {
    let rows = items.map { BatchRenameRow(item: $0, newName: $0.name, issue: nil) }
    return BatchRenamePlan(rows: rows, ruleError: error, groups: [])
  }

  private static func newName(
    for item: BatchRenameItem, rules: [CompiledRenameRule], index: Int, date: String
  ) -> (name: String, stem: String) {
    let (stem, ext) = item.splitName
    var changed = stem
    for rule in rules {
      let start = min(max(rule.startNumber, 0), maxStartNumber)
      changed = rule.apply(to: changed, number: start + index, date: date)
    }
    return (joined(stem: changed, ext: ext), changed)
  }

  /// The date as macOS writes it in a file name: `2026-11-10 at 14.05.09`
  /// (a colon cannot be in a name).
  static func dateFormatter() -> DateFormatter {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
    return formatter
  }
}
