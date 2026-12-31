import Foundation

/// The list of a big archive without reading its data. The exact listing
/// (mtree) unpacks every entry only to print its name, which takes a minute
/// for a few gigabytes; the tool's own table skips the data. The price is the
/// date: to the minute for the last half year, to the day before that.
extension ProcessArchiveReader {
  func readTable() throws -> [ArchiveEntry] {
    // Numbers for the owner: a group's name may hold spaces.
    let table = try list(["-t", "-v", "--numeric-owner", "-f", fileURL.path])
    // A link's line goes on after the name (" link to x"), which a name can
    // hold as well: the plain list of names, in the same order, tells them apart.
    let names = try list(["-t", "-f", fileURL.path])
    return Self.parseTable(table, names: names, now: Date())
  }

  /// Every entry's name as the archive has it.
  func readNames() throws -> [String] {
    try list(["-t", "-f", fileURL.path]).split(separator: UInt8(ascii: "\n"))
      .map { Self.unescapeTable(String(decoding: $0, as: UTF8.self)) }
  }

  private func list(_ arguments: [String]) throws -> Data {
    let command = try ArchiveToolSandbox.command(Self.tool, arguments: arguments)
    let result = try ToolRunner.run(
      command.executable, arguments: command.arguments,
      timeout: Self.listingTimeout, stopWhenStderrContains: Self.passphrasePrompt)
    if result.timedOut { throw ArchiveReadError.timedOut }
    if result.status != 0 { throw Self.classify(result) }
    return result.stdout
  }

  /// `-rw-r--r--  0 0      0      117760 Jul  1  2021 dir/a b.txt`, one line per
  /// entry.
  static func parseTable(
    _ table: Data, names: Data, now: Date, calendar: Calendar = Calendar(identifier: .gregorian)
  ) -> [ArchiveEntry] {
    let lines = table.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
    let listed = names.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
    guard lines.count == listed.count else { return [] }
    return zip(lines, listed).compactMap { line, name in
      entry(line: line, name: name, now: now, calendar: calendar)
    }
  }

  /// Mode, links, owner, group, size, month, day, year or time — then the name.
  private static let columnsBeforeName = 8

  private static func entry(line: Data, name: Data, now: Date, calendar: Calendar)
    -> ArchiveEntry?
  {
    let columns = line.split(
      separator: UInt8(ascii: " "), maxSplits: columnsBeforeName, omittingEmptySubsequences: true
    ).map { String(decoding: $0, as: UTF8.self) }
    guard columns.count >= columnsBeforeName, let type = columns[0].first else { return nil }
    let kind = kind(ofMode: type)
    // The column holds "major,minor" for a device: only a file's size counts.
    var size: Int64 = 0
    if case .file = kind {
      guard let listed = Int64(columns[4]), TarReader.isPlausibleSize(listed) else { return nil }
      size = listed
    }
    let path = unescapeTable(String(decoding: name, as: UTF8.self))
    if path.isEmpty || path == "." || path == "./" { return nil }
    return Self.entry(
      path, kind: kind, size: size,
      modified: date(
        month: columns[5], day: columns[6], yearOrTime: columns[7], now: now, calendar: calendar))
  }

  /// The first letter of the mode column; "h" is a hard link.
  private static func kind(ofMode type: Character) -> Kind {
    switch type {
    case "-": return .file
    case "d": return .folder
    case "l", "h": return .special(.link)
    default: return .special(.device)
    }
  }

  private static let months = [
    "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
  ]

  /// The tool prints the year only for dates more than half a year away: a
  /// time stands for the day nearest to now.
  static func date(
    month: String, day: String, yearOrTime: String, now: Date, calendar: Calendar
  ) -> Date? {
    guard let month = months.firstIndex(of: month), let day = Int(day) else { return nil }
    var parts = DateComponents(month: month + 1, day: day)
    let clock = yearOrTime.split(separator: ":").map { Int($0) }
    guard clock.count == 2 else {
      parts.year = Int(yearOrTime)
      return parts.year == nil ? nil : calendar.date(from: parts)
    }
    guard let hour = clock[0], let minute = clock[1] else { return nil }
    parts.hour = hour
    parts.minute = minute
    let thisYear = calendar.component(.year, from: now)
    let candidates = [thisYear - 1, thisYear, thisYear + 1].compactMap { year -> Date? in
      parts.year = year
      return calendar.date(from: parts)
    }
    return candidates.min {
      abs($0.timeIntervalSince(now)) < abs($1.timeIntervalSince(now))
    }
  }

  private static let escapes: [UInt8: UInt8] = [
    UInt8(ascii: "a"): 7, UInt8(ascii: "b"): 8, UInt8(ascii: "t"): 9, UInt8(ascii: "n"): 10,
    UInt8(ascii: "v"): 11, UInt8(ascii: "f"): 12, UInt8(ascii: "r"): 13,
    UInt8(ascii: "\\"): UInt8(ascii: "\\"),
  ]

  /// The table writes bytes outside printable ASCII as `\ooo`, the common
  /// control characters as `\n`, a backslash as `\\`.
  static func unescapeTable(_ text: String) -> String {
    let input = Array(text.utf8)
    var bytes: [UInt8] = []
    var index = 0
    while index < input.count {
      guard input[index] == UInt8(ascii: "\\"), index + 1 < input.count else {
        bytes.append(input[index])
        index += 1
        continue
      }
      if let plain = escapes[input[index + 1]] {
        bytes.append(plain)
        index += 2
      } else if index + 3 < input.count,
        let value = UInt8(
          String(decoding: input[(index + 1)...(index + 3)], as: UTF8.self), radix: 8)
      {
        bytes.append(value)
        index += 4
      } else {
        bytes.append(input[index])
        index += 1
      }
    }
    return String(decoding: bytes, as: UTF8.self)
  }
}
