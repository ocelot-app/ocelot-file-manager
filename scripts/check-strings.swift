// Checks the String Catalogs (`make strings-check`, part of `make check`):
//   xcrun swift scripts/check-strings.swift [--strict] [--controls FILE]
//     OBJECTS_DIR CATALOG...
// 1. Structure: plural keys carry the categories the language needs, and the
//    placeholders (%@, %lld, %1$@) match the English in number and type — a
//    mismatch garbles the text or crashes at run time. Keys not yet
//    translated in a language the catalog has started are counted; with
//    --strict (a release) they fail too, so a new English string does not
//    block a contribution.
// 2. Width: translations are measured in the system font, no window and no
//    screenshot, against the room of the controls that do not grow with
//    their text (`fixedControls`, `fixedFiles`, and a module's own controls
//    from `--controls`, a JSON list of `Control`). Every other short label
//    (a menu item, a button, a title) may take `labelGrowth` × the English
//    or `labelRoom` points, whichever is more (CLAUDE.md rule 7).
// Prints only the problems, one line each; exit 1 if there is any.
import AppKit

/// How a control shares its room among its labels.
enum Layout: String, Decodable {
  /// A segmented control: every segment is as wide as the widest.
  case segments
  /// Buttons or segments that size to their text, side by side.
  case row
  /// Each label alone (a pop-up button, a column header).
  case each
}

struct Control: Decodable {
  let name: String
  let keys: [String]
  let fontSize: CGFloat
  /// Points the labels may use, the control's padding already taken off.
  let room: CGFloat
  let layout: Layout
  /// Points each label needs beyond its text (bezel, insets, spacing).
  let padding: CGFloat
}

/// Controls with a fixed width, their room read from the code.
var fixedControls = [
  // BatchRenameSheet: a 640 pt sheet with 20 pt margins.
  Control(
    name: "Batch Rename modes", keys: ["Replace Text", "Add Text", "Format", "Change Case"],
    fontSize: 13, room: 600, layout: .segments, padding: 16),
  // SearchFilterBar: `.frame(width: 230)`.
  Control(
    name: "Search In", keys: ["Name", "Contents", "Everything"], fontSize: 13, room: 230,
    layout: .segments, padding: 12),
  // SearchFilterBar: a pop-up button, `.frame(width: 160)`; the arrows take about 30 pt.
  Control(
    name: "Search scope", keys: ["This Folder", "Include Subfolders"], fontSize: 13, room: 160,
    layout: .each, padding: 30),
  // SearchFilterBar: the filter pop-up buttons are `.frame(maxWidth: 170)` and
  // clip a longer title; the arrows take about 30 pt.
  Control(
    name: "Search kind", keys: ["Any Kind", "Folders", "Documents", "Images", "Videos", "Audio", "Archives"],
    fontSize: 13, room: 170, layout: .each, padding: 30),
  Control(
    name: "Search date",
    keys: ["Any Date", "Today", "This Week", "This Month", "This Year", "Older Than a Year"],
    fontSize: 13, room: 170, layout: .each, padding: 30),
  Control(
    name: "Search size", keys: ["Any Size", "< 1 MB", "1–10 MB", "10–100 MB", "100 MB – 1 GB", "> 1 GB"],
    fontSize: 13, room: 170, layout: .each, padding: 30),
  Control(
    name: "Search match", keys: ["Plain Text", "Regex"], fontSize: 13, room: 170, layout: .each,
    padding: 30),
  // SearchFilterBar: the results-grouping pop-up is `.frame(maxWidth: 160)`.
  Control(
    name: "Search grouping", keys: ["No Grouping", "By Folder", "By Match"], fontSize: 13,
    room: 160, layout: .each, padding: 30),
  // SearchFilterBar: the tags menu is `.frame(maxWidth: 125)`.
  Control(
    name: "Search tags", keys: ["Tags", "Tags (%lld)"], fontSize: 13, room: 125, layout: .each,
    padding: 30),
  // ArchivePasswordSheet: a 360 pt sheet with 20 pt margins, Cancel and Unlock side by side.
  Control(
    name: "Archive password buttons", keys: ["Cancel", "Unlock"], fontSize: 13, room: 320,
    layout: .row, padding: 28),
  // ConflictSheetView: a 560 pt sheet, Stop on the left and up to four choices.
  Control(
    name: "Conflict buttons", keys: ["Stop", "Skip", "Replace", "Keep Both", "Merge"],
    fontSize: 13, room: 520, layout: .row, padding: 28),
]

/// Files whose every short label sits in a control that does not grow.
let fixedFiles: [String: (fontSize: CGFloat, room: CGFloat, padding: CGFloat)] = [
  "ColumnLayout.swift": (11, 150, 10),  // a column header at a typical width
  "ToolbarItems.swift": (11, 96, 0),  // a toolbar label under its icon
  "ToolbarControls.swift": (11, 96, 0),
]

/// How far a short label may outgrow the English, taken from the system's own
/// translations: 99 % of the menu and button labels of the system file
/// manager and AppKit stay within 1.7 × or 220 pt in the languages we ship.
/// Past that a label widens its menu or sheet for every other item.
let labelGrowth: CGFloat = 1.7
/// Room any short label may take whatever the English: short English words
/// ("Go Up", "Retry") have no shorter equal in most languages.
let labelRoom: CGFloat = 220
/// A control's label has a few words and no full stop; a sentence wraps.
let labelWords = 5

let pluralCategories: [String: [String]] = [
  "uk": ["few", "many", "one", "other"], "ru": ["few", "many", "one", "other"],
  "pl": ["few", "many", "one", "other"], "cs": ["few", "many", "one", "other"],
  "sk": ["few", "many", "one", "other"], "ro": ["few", "one", "other"],
  "hr": ["few", "one", "other"], "he": ["many", "one", "other", "two"],
  "ar": ["few", "many", "one", "other", "two", "zero"],
  "ja": [], "ko": [], "zh-Hans": [], "zh-Hant": [], "vi": [], "th": [], "id": [], "ms": [],
]
let defaultCategories = ["one", "other"]

var problems: [String] = []
var untranslated: [String: Int] = [:]
var args = CommandLine.arguments.dropFirst()
var strict = false
while let flag = args.first, flag.hasPrefix("--") {
  args = args.dropFirst()
  if flag == "--strict" {
    strict = true
  } else if flag == "--controls", let file = args.first {
    args = args.dropFirst()
    do {
      let data = try Data(contentsOf: URL(fileURLWithPath: file))
      fixedControls += try JSONDecoder().decode([Control].self, from: data)
    } catch {
      print("check-strings: cannot read \(file): \(error)")
      exit(2)
    }
  }
}
guard let objects = args.first, args.count >= 2 else {
  print("usage: check-strings.swift [--strict] [--controls FILE] OBJECTS_DIR CATALOG...")
  exit(2)
}

// MARK: - Reading

/// The source file name each key comes from (the compiler's .stringsdata).
func keyFiles(_ dir: String) -> [String: String] {
  var files: [String: String] = [:]
  let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
  for name in names where name.hasSuffix(".stringsdata") {
    guard let data = FileManager.default.contents(atPath: dir + "/" + name),
      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let source = json["source"] as? String,
      let tables = json["tables"] as? [String: [[String: Any]]]
    else { continue }
    for entries in tables.values {
      for entry in entries {
        if let key = entry["key"] as? String { files[key] = (source as NSString).lastPathComponent }
      }
    }
  }
  return files
}

/// The forms of one localization: [""] for a plain string, else plural categories.
func forms(_ localization: [String: Any]) -> [String: String] {
  if let unit = localization["stringUnit"] as? [String: Any], let value = unit["value"] as? String {
    return ["": value]
  }
  let variations = localization["variations"] as? [String: Any]
  let plural = variations?["plural"] as? [String: [String: Any]] ?? [:]
  var result: [String: String] = [:]
  for (category, entry) in plural {
    let unit = entry["stringUnit"] as? [String: Any]
    result[category] = unit?["value"] as? String ?? ""
  }
  return result
}

// MARK: - Placeholders and width

let placeholder = try NSRegularExpression(pattern: "%(?:([0-9]+)\\$)?(@|lld|llu|ld|lu|d|f|lf)")

/// Placeholder types by position: "%2$@" is position 2, plain ones count up.
func placeholders(_ text: String) -> [Int: String] {
  var result: [Int: String] = [:]
  var next = 0
  let range = NSRange(text.startIndex..., in: text)
  for match in placeholder.matches(in: text, range: range) {
    next += 1
    let position = Range(match.range(at: 1), in: text).flatMap { Int(text[$0]) } ?? next
    if let type = Range(match.range(at: 2), in: text) { result[position] = String(text[type]) }
  }
  return result
}

/// What a placeholder looks like on screen, the same for every language:
/// a count is a two-digit number, anything else a short name.
func sample(_ text: String) -> String {
  var result = ""
  var rest = text[...]
  let range = NSRange(text.startIndex..., in: text)
  for match in placeholder.matches(in: text, range: range) {
    guard let whole = Range(match.range, in: text), let type = Range(match.range(at: 2), in: text)
    else { continue }
    result += rest[rest.startIndex..<whole.lowerBound]
    result += text[type] == "@" ? "Document" : "88"
    rest = text[whole.upperBound...]
  }
  return result + rest
}

func width(_ text: String, _ size: CGFloat) -> CGFloat {
  let font = NSFont.systemFont(ofSize: size)
  let lines = sample(text).components(separatedBy: "\n")
  return lines.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
}

/// A control's label, with words of its own: "%1$@ (%2$@)" is all placeholder
/// and its width is the width of whatever fills it.
func isLabel(_ english: String) -> Bool {
  let range = NSRange(english.startIndex..., in: english)
  let words = placeholder.stringByReplacingMatches(in: english, range: range, withTemplate: "")
  return english.split(separator: " ").count <= labelWords && !english.contains(".")
    && !english.contains("\n") && words.filter(\.isLetter).count >= 2
}

/// Points the labels of `control` take in one language (its widest form each).
func used(_ control: Control, _ texts: [String: [String]]) -> CGFloat? {
  let widths = control.keys.compactMap { key in
    texts[key].map { forms in forms.map { width($0, control.fontSize) }.max() ?? 0 }
  }
  guard widths.count == control.keys.count, let widest = widths.max() else { return nil }
  let count = CGFloat(widths.count)
  switch control.layout {
  case .segments: return (widest + control.padding) * count
  case .row: return widths.reduce(0, +) + control.padding * count
  case .each: return widest + control.padding
  }
}

// MARK: - Checking

let files = keyFiles(objects)
var english: [String: String] = [:]
var texts: [String: [String: [String]]] = [:]  // language → key → forms

for catalog in args.dropFirst() {
  guard let data = FileManager.default.contents(atPath: catalog),
    let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
    let strings = json["strings"] as? [String: [String: Any]]
  else {
    problems.append("\(catalog): cannot be read as a String Catalog")
    continue
  }
  var languages = Set<String>()
  for entry in strings.values {
    languages.formUnion((entry["localizations"] as? [String: Any] ?? [:]).keys)
  }
  languages.remove("en")
  for (key, entry) in strings.sorted(by: { $0.key < $1.key }) {
    if entry["shouldTranslate"] as? Bool == false || entry["extractionState"] as? String == "stale"
      || key.trimmingCharacters(in: .whitespaces).isEmpty
    {
      continue
    }
    let localizations = entry["localizations"] as? [String: [String: Any]] ?? [:]
    let source = localizations["en"].flatMap { forms($0)[""] } ?? key
    english[key] = source
    for lang in languages.sorted() {
      guard let localization = localizations[lang] else {
        untranslated[lang, default: 0] += 1
        if strict { problems.append("\(lang): not translated: \(key)") }
        continue
      }
      let variants = forms(localization)
      if variants[""] == nil {
        let wanted = pluralCategories[lang] ?? defaultCategories
        if variants.keys.sorted() != wanted {
          problems.append("\(lang): plural forms \(variants.keys.sorted()), wanted \(wanted): \(key)")
        }
      }
      for text in variants.values where text.isEmpty {
        problems.append("\(lang): empty: \(key)")
      }
      for text in variants.values where !text.isEmpty && placeholders(text) != placeholders(source) {
        problems.append("\(lang): placeholders differ from the English: \(key) → \(text)")
      }
      texts[lang, default: [:]][key] = Array(variants.values)
    }
  }
}

for (lang, keys) in texts.sorted(by: { $0.key < $1.key }) {
  for control in fixedControls {
    guard let points = used(control, keys), points > control.room else { continue }
    let labels = control.keys.compactMap { keys[$0]?.first }.joined(separator: " | ")
    problems.append(
      "\(lang): \(control.name) need \(Int(points)) of \(Int(control.room)) pt: \(labels)")
  }
  let controlled = Set(fixedControls.flatMap(\.keys))
  for (key, forms) in keys.sorted(by: { $0.key < $1.key }) where !controlled.contains(key) {
    guard let source = english[key], isLabel(source) else { continue }
    let file = files[key]
    if let file, let room = fixedFiles[file] {
      for text in Set(forms) where width(text, room.fontSize) + room.padding > room.room {
        let points = Int(width(text, room.fontSize) + room.padding)
        problems.append("\(lang): \(points) of \(Int(room.room)) pt (\(file)): \(text)")
      }
      continue
    }
    let allowed = max(width(source, NSFont.systemFontSize) * labelGrowth, labelRoom)
    for text in Set(forms) where width(text, NSFont.systemFontSize) > allowed {
      let points = Int(width(text, NSFont.systemFontSize))
      problems.append("\(lang): \(points) of \(Int(allowed)) pt (\(file ?? "?")): \(source) → \(text)")
    }
  }
}

for line in problems { print(line) }
if !strict {
  for (lang, count) in untranslated.sorted(by: { $0.key < $1.key }) {
    print("\(lang): \(count) keys not translated yet (a release runs with --strict)")
  }
}
exit(problems.isEmpty ? 0 : 1)
