import Foundation

/// Where added text or a number goes, relative to the name.
public enum BatchRenamePosition: String, CaseIterable, Hashable, Sendable {
  case beforeName
  case afterName
}

/// What Format writes in place of each name: a number (plain or padded to
/// five digits) or the date and time the preview was made.
public enum BatchRenameFormatStyle: String, CaseIterable, Hashable, Sendable {
  case nameAndIndex
  case nameAndCounter
  case nameAndDate
}

public enum BatchRenameCase: String, CaseIterable, Hashable, Sendable {
  case uppercase
  case lowercase
  case titleCase
}

/// One rename rule. Every rule acts on the name without its extension
/// (`BatchRenameItem.splitName`); the planner applies a list of them in order.
public enum BatchRenameRule: Hashable, Sendable {
  /// Every occurrence of `find`, or every match of it as a regular expression
  /// (`$1` templates in `replacement`).
  case replaceText(find: String, replacement: String, isRegularExpression: Bool)
  case addText(String, position: BatchRenamePosition)
  /// The name becomes `text` and a number or date, the number on `position`'s
  /// side; an empty `text` keeps the current name.
  case format(
    BatchRenameFormatStyle, text: String, position: BatchRenamePosition, startNumber: Int)
  case changeCase(BatchRenameCase)
}

/// Rule text that cannot be used: the preview names it and Rename waits.
public struct BatchRenameRuleError: Error, Hashable, Sendable {
  public let message: String
}

/// A rule made ready to apply: the regular expression compiled once, not per name.
struct CompiledRenameRule {
  private let rule: BatchRenameRule
  private let expression: NSRegularExpression?

  /// Five digits keep up to 99 999 names in order: `Trip 00001`.
  static let counterDigits = 5

  init(_ rule: BatchRenameRule) throws {
    self.rule = rule
    guard case .replaceText(let find, _, true) = rule, !find.isEmpty else {
      expression = nil
      return
    }
    do {
      expression = try NSRegularExpression(pattern: find)
    } catch {
      throw BatchRenameRuleError(
        message: String(localized: "The regular expression is not valid."))
    }
  }

  /// `stem` after the rule; `number` is the item's place in the batch,
  /// counted from the format's start number; `date` is already formatted.
  func apply(to stem: String, number: Int, date: String) -> String {
    switch rule {
    case .replaceText(let find, let replacement, _):
      guard !find.isEmpty else { return stem }
      guard let expression else {
        return stem.replacingOccurrences(of: find, with: replacement)
      }
      return Self.replacingMatches(of: expression, in: stem, template: replacement)
    case .addText(let text, .beforeName): return text + stem
    case .addText(let text, .afterName): return stem + text
    case .format(let style, let text, let position, _):
      let value = Self.formatValue(style, number: number, date: date)
      // No text: the number or date joins the current name.
      let base = text.isEmpty ? stem : text
      return position == .afterName ? "\(base) \(value)" : "\(value) \(base)"
    case .changeCase(.uppercase): return stem.uppercased()
    case .changeCase(.lowercase): return stem.lowercased()
    case .changeCase(.titleCase): return stem.capitalized
    }
  }

  /// What `stringByReplacingMatches` gives, except that it stops once the
  /// task is cancelled: a pattern that backtracks badly can search one name
  /// for minutes, and the engine reports progress while it searches.
  /// A cancelled result is incomplete; the caller drops it.
  static func replacingMatches(
    of expression: NSRegularExpression, in text: String, template: String
  ) -> String {
    let source = text as NSString
    var result = ""
    var copied = 0
    expression.enumerateMatches(
      in: text, options: .reportProgress, range: NSRange(location: 0, length: source.length)
    ) { match, _, stop in
      guard !Task.isCancelled else {
        stop.pointee = true
        return
      }
      guard let match else { return }
      let between = NSRange(location: copied, length: match.range.location - copied)
      result += source.substring(with: between)
      result += expression.replacementString(for: match, in: text, offset: 0, template: template)
      copied = NSMaxRange(match.range)
    }
    return result + source.substring(from: copied)
  }

  private static func formatValue(_ style: BatchRenameFormatStyle, number: Int, date: String)
    -> String
  {
    switch style {
    case .nameAndIndex: return String(number)
    case .nameAndCounter:
      let digits = String(number)
      return String(repeating: "0", count: max(0, counterDigits - digits.count)) + digits
    case .nameAndDate: return date
    }
  }

  /// The number the first item gets (Format's "Start numbers at"); 0 for
  /// rules without numbers.
  var startNumber: Int {
    guard case .format(_, _, _, let start) = rule else { return 0 }
    return start
  }

  /// Every item gets the same date, so equal names are told apart by a counter.
  var numbersDuplicates: Bool {
    guard case .format(.nameAndDate, _, _, _) = rule else { return false }
    return true
  }
}
