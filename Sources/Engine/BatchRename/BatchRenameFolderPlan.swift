import Foundation

/// One folder's share of a batch: which new names collide, and in which
/// order the renames run. Names collide only within their own folder.
struct BatchRenameFolderPlan {
  typealias Names = [(name: String, stem: String)]

  private let items: [BatchRenameItem]
  /// This folder's rows, in batch order.
  private let indices: [Int]
  private let folder: BatchRenameFolder
  /// Names in the folder other than the batch items' own.
  private let outsideKeys: Set<String>
  private let oldKeys: Set<String>

  init(items: [BatchRenameItem], indices: [Int], folder: BatchRenameFolder) {
    self.items = items
    self.indices = indices
    self.folder = folder
    oldKeys = Set(indices.map { folder.key(items[$0].name) })
    outsideKeys = Set(folder.names.map(folder.key)).subtracting(oldKeys)
  }

  private func isChanged(_ index: Int, _ names: Names) -> Bool {
    names[index].name != items[index].name
  }

  /// Names nobody gives up: items outside the batch and batch items that keep theirs.
  private func keptKeys(_ names: Names) -> Set<String> {
    let unchanged = indices.filter { !isChanged($0, names) }
    return outsideKeys.union(unchanged.map { folder.key(items[$0].name) })
  }

  /// Equal new names get the keep-both counter, in batch order: `Trip 2026-…`,
  /// `Trip 2026-… 2`. Only for rules that give every item the same name.
  func numberDuplicates(_ names: inout Names) {
    var taken = keptKeys(names)
    for index in indices where isChanged(index, names) {
      let ext = items[index].splitName.ext
      var (name, stem) = names[index]
      var counter = 2
      while taken.contains(folder.key(name)) {
        stem = "\(names[index].stem) \(counter)"
        name = BatchRenamePlanner.joined(stem: stem, ext: ext)
        counter += 1
      }
      taken.insert(folder.key(name))
      names[index] = (name, stem)
    }
  }

  /// Every row of this folder with its issue, if any.
  func rows(names: Names) -> [(index: Int, row: BatchRenameRow)] {
    let kept = keptKeys(names)
    var issues: [Int: BatchRenameIssue] = [:]
    var newKeys: [String: Int] = [:]
    for index in indices where isChanged(index, names) {
      let (name, stem) = names[index]
      if let issue = BatchRenameIssue.of(name, stem: stem, oldName: items[index].name) {
        issues[index] = issue
      } else {
        newKeys[folder.key(name), default: 0] += 1
      }
    }
    return indices.map { index in
      let name = names[index].name
      guard isChanged(index, names), issues[index] == nil else {
        return (index, BatchRenameRow(item: items[index], newName: name, issue: issues[index]))
      }
      let key = folder.key(name)
      let issue: BatchRenameIssue? =
        kept.contains(key)
        ? .existingItem : (newKeys[key, default: 0] > 1 ? .duplicateInBatch : nil)
      return (index, BatchRenameRow(item: items[index], newName: name, issue: issue))
    }
  }

  /// The renames in an order where each name is free when it is taken. With
  /// unique new names every item waits for at most one other (the one holding
  /// its new name) and is waited for by at most one, so the items form
  /// chains, run from their free end, and cycles, broken by one temporary
  /// name. A case-only rename waits for nobody: the name it takes is its own.
  func steps(names: Names) -> [[BatchRenameStep]] {
    let changed = indices.filter { isChanged($0, names) }
    let rowByOldKey = Dictionary(
      changed.map { (folder.key(items[$0].name), $0) }, uniquingKeysWith: { first, _ in first })
    var blocker: [Int: Int] = [:]
    var waiting: Set<Int> = []
    for index in changed {
      if let holder = rowByOldKey[folder.key(names[index].name)], holder != index {
        blocker[index] = holder
        waiting.insert(holder)
      }
    }
    var done: Set<Int> = []
    var groups: [[BatchRenameStep]] = []
    for index in changed where !waiting.contains(index) {
      var chain = [index]
      while let next = blocker[chain[chain.count - 1]], chain.count <= changed.count {
        chain.append(next)
      }
      done.formUnion(chain)
      groups.append(chain.reversed().map { step($0, names) })
    }
    var taken = outsideKeys.union(oldKeys).union(changed.map { folder.key(names[$0].name) })
    for index in changed where !done.contains(index) {
      let cycle = self.cycle(from: index, blocker: blocker)
      done.formUnion(cycle)
      let temporary = BatchRenamePlanner.temporaryName(for: items[index].name) {
        taken.contains(folder.key($0))
      }
      taken.insert(folder.key(temporary))
      // The first item steps aside, the others follow each other into the
      // names freed one by one, and the first takes the last name freed.
      groups.append(
        [BatchRenameStep(row: index, name: temporary, isTemporary: true)]
          + cycle.dropFirst().reversed().map { step($0, names) } + [step(index, names)])
    }
    return groups
  }

  /// The items of the cycle through `start`, in waiting order.
  private func cycle(from start: Int, blocker: [Int: Int]) -> [Int] {
    var cycle = [start]
    var current = blocker[start]
    while let next = current, next != start, cycle.count <= blocker.count {
      cycle.append(next)
      current = blocker[next]
    }
    return cycle
  }

  private func step(_ index: Int, _ names: Names) -> BatchRenameStep {
    BatchRenameStep(row: index, name: names[index].name, isTemporary: false)
  }
}
