import Foundation

/// Browser-style back/forward history for one pane.
public struct NavigationHistory: Hashable, Sendable {
  public private(set) var current: URL?
  public private(set) var backStack: [URL] = []
  public private(set) var forwardStack: [URL] = []

  public init(current: URL? = nil) { self.current = current }

  public var canGoBack: Bool { !backStack.isEmpty }
  public var canGoForward: Bool { !forwardStack.isEmpty }

  /// Navigating to a new location pushes the current one and clears forward.
  public mutating func visit(_ url: URL) {
    if let current, current == url { return }
    if let current { backStack.append(current) }
    current = url
    forwardStack.removeAll()
  }

  /// The current folder moved on disk: keep history, swap the current entry.
  public mutating func replaceCurrent(with url: URL) {
    current = url
  }

  @discardableResult
  public mutating func goBack() -> URL? {
    guard let previous = backStack.popLast() else { return nil }
    if let current { forwardStack.append(current) }
    current = previous
    return previous
  }

  @discardableResult
  public mutating func goForward() -> URL? {
    guard let next = forwardStack.popLast() else { return nil }
    if let current { backStack.append(current) }
    current = next
    return next
  }
}
