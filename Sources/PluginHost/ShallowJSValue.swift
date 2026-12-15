import Foundation
import JavaScriptCore

/// Reads plugin-returned values one level at a time. `toDictionary()` /
/// `toArray()` copy the whole object graph into Foundation containers and
/// release them recursively, so a deeply nested value from a plugin would end
/// the host on the queue's stack — the shape is read here and nothing deeper
/// is ever converted. Call only on the plugin's queue.
enum ShallowJSValue {
  /// Command-line arguments beyond this are a misuse, not a tool invocation.
  static let maxArguments = 256
  /// Longer strings are not a file path, a symbol name or an argument.
  static let maxStringLength = 64 * 1_024

  /// A JS array of strings; nil when it is not an array, holds anything else,
  /// or is longer than `maxArguments`.
  static func strings(_ value: JSValue, max: Int = maxArguments) -> [String]? {
    guard value.isArray, let count = Int(exactly: value.forProperty("length").toDouble()),
      count <= max
    else { return nil }
    var result: [String] = []
    result.reserveCapacity(count)
    for index in 0..<count {
      guard let text = string(value.atIndex(index)) else { return nil }
      result.append(text)
    }
    return result
  }

  /// `{path: string | number | {symbol, color} | null}` read for the requested
  /// paths only; anything else the provider returned is ignored.
  static func columnValues(_ object: JSValue, paths: [String]) -> [String: ColumnValue] {
    var values: [String: ColumnValue] = [:]
    for path in paths {
      let value = object.forProperty(path)
      guard let value, !value.isUndefined else { continue }
      values[path] = columnValue(value)
    }
    return values
  }

  static func columnValue(_ value: JSValue) -> ColumnValue {
    if let text = string(value) { return ColumnValue(wire: .string(text)) }
    if value.isNumber { return ColumnValue(wire: .number(value.toDouble())) }
    guard value.isObject else { return .empty }
    var fields: [String: JSONValue] = [:]
    for key in ["symbol", "color"] {
      if let text = string(value.forProperty(key)) { fields[key] = .string(text) }
    }
    return ColumnValue(wire: .object(fields))
  }

  private static func string(_ value: JSValue?) -> String? {
    guard let value, value.isString, let text = value.toString(), text.count <= maxStringLength
    else { return nil }
    return text
  }
}
