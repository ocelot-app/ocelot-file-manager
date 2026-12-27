/// Lets one at a time through, in the order they came.
@MainActor
final class Turns {
  private var isTaken = false
  private var waiting: [CheckedContinuation<Void, Never>] = []

  func run<T>(_ work: () async -> T) async -> T {
    if isTaken {
      await withCheckedContinuation { waiting.append($0) }
    } else {
      isTaken = true
    }
    // The turn is handed on without being given up in between: someone who
    // comes at that moment goes to the end.
    defer {
      if waiting.isEmpty { isTaken = false } else { waiting.removeFirst().resume() }
    }
    return await work()
  }
}
