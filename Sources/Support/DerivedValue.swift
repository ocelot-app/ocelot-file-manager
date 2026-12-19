import Observation

/// A value computed from observable state that announces a change only when
/// the result differs. A view reading `value` re-renders when what it shows
/// changes, not whenever an input it looked at was touched. The source is
/// held weakly: the value is usually stored on the source itself.
@MainActor
@Observable
final class DerivedValue<Source: AnyObject, Value: Equatable> {
  private(set) var value: Value
  @ObservationIgnored private weak var source: Source?
  @ObservationIgnored private let compute: @MainActor (Source) -> Value

  init(_ source: Source, _ compute: @escaping @MainActor (Source) -> Value) {
    value = compute(source)
    self.source = source
    self.compute = compute
    track()
  }

  /// Reads the value now, for a writer that must see its own change at once
  /// (a text field reading back what was typed).
  func refresh() {
    guard let source else { return }
    let fresh = compute(source)
    if fresh != value { value = fresh }
  }

  /// Observation reports a change once, before it happens: the new value is
  /// read on the next turn of the main actor, then watched again.
  private func track() {
    guard let source else { return }
    let fresh = withObservationTracking {
      compute(source)
    } onChange: { [weak self] in
      Task { @MainActor in self?.track() }
    }
    if fresh != value { value = fresh }
  }
}

/// Derived values of one source, one per key; the first request for a key
/// decides how its value is computed.
@MainActor
final class DerivedValues<Source: AnyObject> {
  private var values: [String: AnyObject] = [:]

  func value<Value: Equatable>(
    _ key: String, of source: Source, _ compute: @escaping @MainActor (Source) -> Value
  ) -> DerivedValue<Source, Value> {
    if let known = values[key] as? DerivedValue<Source, Value> { return known }
    let derived = DerivedValue(source, compute)
    values[key] = derived
    return derived
  }
}
