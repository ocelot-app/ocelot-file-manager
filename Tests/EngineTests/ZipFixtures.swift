import Foundation

/// Runs a tool every macOS ships (`zip`, `ditto`, `tar`) to build a fixture.
@discardableResult
func runTool(_ tool: String, _ arguments: [String], cwd: URL? = nil) throws -> String {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: tool)
  process.arguments = arguments
  if let cwd { process.currentDirectoryURL = cwd }
  let out = Pipe()
  let err = Pipe()
  process.standardOutput = out
  process.standardError = err
  try process.run()
  let stdout = out.fileHandleForReading.readDataToEndOfFile()
  let stderr = err.fileHandleForReading.readDataToEndOfFile()
  process.waitUntilExit()
  guard process.terminationStatus == 0 else {
    throw NSError(
      domain: "fixture", code: Int(process.terminationStatus),
      userInfo: [NSLocalizedDescriptionKey: String(decoding: stderr, as: UTF8.self)])
  }
  return String(decoding: stdout, as: UTF8.self)
}

extension Sandbox {
  /// Hand-built stored zip: one local header + central directory per entry,
  /// with full control over names, sizes and CRCs (for hostile fixtures).
  func craftZip(
    _ name: String, entries: [(name: String, data: Data, declaredSize: UInt32?, crc: UInt32?)]
  ) throws -> URL {
    var file = Data()
    var central = Data()
    func le16(_ v: UInt16) -> Data { Data([UInt8(v & 0xFF), UInt8(v >> 8)]) }
    func le32(_ v: UInt32) -> Data { le16(UInt16(v & 0xFFFF)) + le16(UInt16(v >> 16)) }
    for entry in entries {
      let nameBytes = Data(entry.name.utf8)
      let size = entry.declaredSize ?? UInt32(entry.data.count)
      let crc = entry.crc ?? CRC32.checksum(entry.data)
      let offset = UInt32(file.count)
      // Local header: signature, version, flags (UTF-8), method, time, date, crc, sizes, name length, extra length.
      var local = le32(0x0403_4B50)
      for field in [le16(20), le16(0x0800), le16(0), le16(0), le16(0)] { local.append(field) }
      for field in [le32(crc), le32(UInt32(entry.data.count)), le32(size)] { local.append(field) }
      local.append(le16(UInt16(nameBytes.count)))
      local.append(le16(0))
      local.append(nameBytes)
      local.append(entry.data)
      file.append(local)
      // Central header: same fields plus comment/disk/attributes and the local header offset.
      var header = le32(0x0201_4B50)
      for field in [le16(20), le16(20), le16(0x0800), le16(0), le16(0), le16(0)] {
        header.append(field)
      }
      for field in [le32(crc), le32(UInt32(entry.data.count)), le32(size)] { header.append(field) }
      for field in [le16(UInt16(nameBytes.count)), le16(0), le16(0), le16(0), le16(0)] {
        header.append(field)
      }
      header.append(le32(0))
      header.append(le32(offset))
      header.append(nameBytes)
      central.append(header)
    }
    let centralOffset = UInt32(file.count)
    file.append(central)
    var end = le32(0x0605_4B50)
    for field in [le16(0), le16(0), le16(UInt16(entries.count)), le16(UInt16(entries.count))] {
      end.append(field)
    }
    end.append(le32(UInt32(central.count)))
    end.append(le32(centralOffset))
    end.append(le16(0))
    file.append(end)
    let url = root.appendingPathComponent(name)
    try file.write(to: url)
    return url
  }
}
