import Foundation
import Observation

/// The Batch Rename sheet: one rule, chosen by mode, and the preview of
/// every new name. The preview is planned again on every change; Rename
/// waits until the folders are read and no row is red.
@MainActor
@Observable
final class BatchRenameModel: Identifiable {
  enum Mode: String, CaseIterable, Identifiable {
    case replaceText
    case addText
    case format
    case changeCase

    var id: String { rawValue }
  }

  let items: [BatchRenameItem]
  /// What Name and Date writes: the moment the sheet opened, the same for every item.
  let date: Date

  var mode: Mode = .replaceText { didSet { replan() } }
  var find = "" { didSet { replan() } }
  var replacement = "" { didSet { replan() } }
  var isRegularExpression = false { didSet { replan() } }
  var addedText = "" { didSet { replan() } }
  var addPosition: BatchRenamePosition = .afterName { didSet { replan() } }
  var formatStyle: BatchRenameFormatStyle = .nameAndIndex { didSet { replan() } }
  var formatText = "" { didSet { replan() } }
  var formatPosition: BatchRenamePosition = .afterName { didSet { replan() } }
  var startNumber = 1 { didSet { replan() } }
  var letterCase: BatchRenameCase = .uppercase { didSet { replan() } }

  /// Every name in the batch's folders; nil while they are being read.
  private(set) var folders: [String: BatchRenameFolder]?
  private(set) var plan: BatchRenamePlan

  init(items: [BatchRenameItem], date: Date = Date()) {
    self.items = items
    self.date = date
    plan = BatchRenamePlanner.plan(items, rules: [], folders: [:], date: date)
  }

  /// Reads the folders off the main actor (`read` is injected for tests).
  func loadFolders(
    read: @escaping @Sendable (Set<String>) -> [String: BatchRenameFolder] = {
      BatchRenameFolders.read($0)
    }
  ) async {
    let parents = Set(items.map(\.parentPath))
    let loaded = await Task.detached(priority: .userInitiated) { read(parents) }.value
    folders = loaded
    replan()
  }

  var rule: BatchRenameRule {
    switch mode {
    case .replaceText:
      return .replaceText(
        find: find, replacement: replacement, isRegularExpression: isRegularExpression)
    case .addText: return .addText(addedText, position: addPosition)
    case .format:
      return .format(
        formatStyle, text: formatText, position: formatPosition, startNumber: startNumber)
    case .changeCase: return .changeCase(letterCase)
    }
  }

  /// Rename was pressed and the pane is checking for locked items.
  var isCommitting = false

  var canRename: Bool { folders != nil && plan.canRun && !isCommitting }

  /// The plan again, with `skipped` items keeping their names.
  func plan(keeping skipped: Set<URL>) -> BatchRenamePlan {
    BatchRenamePlanner.plan(
      items, rules: [rule], folders: folders ?? [:], date: date, keepingNames: skipped)
  }

  /// Under the preview: what Rename will do, or why it cannot.
  var summary: String {
    guard folders != nil else { return String(localized: "Reading the folder…") }
    if let error = plan.ruleError { return error.message }
    let issues = plan.issueCount
    if issues == 1 { return String(localized: "1 name can’t be used.") }
    if issues > 1 { return String(localized: "\(issues) names can’t be used.") }
    let changed = plan.changedCount
    if changed == 0 { return String(localized: "No name changes.") }
    return String(localized: "\(changed) of \(items.count) names will change.")
  }

  /// The regular expression's problem, shown under the Find field.
  var patternError: String? {
    mode == .replaceText && isRegularExpression ? plan.ruleError?.message : nil
  }

  private func replan() {
    plan = BatchRenamePlanner.plan(items, rules: [rule], folders: folders ?? [:], date: date)
  }
}

extension BatchRenameItem {
  /// A link is renamed as a link: named like a file whatever it points to.
  init(_ item: FileItem) {
    let kind: Kind = item.isPackage ? .package : (item.isNavigable ? .folder : .file)
    self.init(url: item.url, kind: kind)
  }
}
