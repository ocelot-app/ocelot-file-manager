import CommonCrypto
import Foundation

/// The system tools an update runs, each confined (`ArchiveToolSandbox`):
/// `bzip2` to read a bzip2 stream, and `tar` to compress a finished tar.
/// Every run stops when the task is cancelled, and none may write outside the update's own hidden folder.
enum ArchiveUpdateTools {
  static let tar = ProcessArchiveReader.tool
  static let bzip2 = "/usr/bin/bzip2"
  /// An update may compress or list gigabytes; past this the tool is stuck.
  static let timeout: TimeInterval = 60 * 60

  /// How a tar stream is wrapped; the value is the option `tar` takes for it.
  enum Compression: String {
    case gzip = "-z"
    case xz = "-J"
    case bzip2 = "-j"
  }

  /// Compresses `plain` (a file in `folder`) into `output` (in `folder`
  /// too). The raw format adds no header of its own: the result is the
  /// file's bytes, compressed.
  static func compress(_ plain: URL, to output: URL, as compression: Compression, in folder: URL)
    throws
  {
    let command = try ArchiveToolSandbox.command(
      tar,
      arguments: [
        "-c", "--format=raw", "--no-mac-metadata", compression.rawValue, "-f", output.path,
        "-C", folder.path, plain.lastPathComponent,
      ], writable: folder)
    try check(
      ToolRunner.run(
        command.executable, arguments: command.arguments, timeout: timeout,
        shouldStop: { Task.isCancelled }))
  }

  /// Decompresses a bzip2 file into `output`.
  static func decompressBzip2(_ archive: URL, to output: URL) throws {
    guard FileManager.default.createFile(atPath: output.path, contents: nil) else {
      throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: output.path])
    }
    let handle = try FileHandle(forWritingTo: output)
    defer { try? handle.close() }
    var failure: Error?
    try streamBzip2(archive) { chunk in
      do {
        try handle.write(contentsOf: chunk)
        return true
      } catch {
        failure = error
        return false
      }
    }
    if let failure { throw failure }
  }

  /// SHA-256 of what a bzip2 file decompresses to.
  static func digestOfBzip2(_ archive: URL) throws -> Data {
    var context = CC_SHA256_CTX()
    CC_SHA256_Init(&context)
    try streamBzip2(archive) { chunk in
      chunk.withUnsafeBytes { _ = CC_SHA256_Update(&context, $0.baseAddress, CC_LONG($0.count)) }
      return true
    }
    var bytes = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
    CC_SHA256_Final(&bytes, &context)
    return Data(bytes)
  }

  /// What `bzip2` says of bytes after the last stream; it leaves them out
  /// and reports success.
  private static let ignoredRest = "trailing garbage"

  private static func streamBzip2(_ archive: URL, to sink: (Data) -> Bool) throws {
    guard FileManager.default.isExecutableFile(atPath: bzip2) else {
      throw ArchiveUpdateError.toolFailed("\(bzip2) is missing")
    }
    let command = try ArchiveToolSandbox.command(bzip2, arguments: ["-dc", archive.path])
    let result = try ToolRunner.run(
      command.executable, arguments: command.arguments, timeout: timeout,
      shouldStop: { Task.isCancelled }, sink: sink)
    try check(result)
    guard !result.stderr.contains(ignoredRest) else {
      throw ArchiveUpdateError.unsupported("data after the end of the compressed stream")
    }
  }

  /// A run that was stopped for the task's cancellation is a cancellation.
  static func check(_ result: ToolRunner.Result) throws {
    try Task.checkCancellation()
    if result.timedOut { throw ArchiveUpdateError.toolFailed("timed out") }
    guard result.status == 0 else {
      throw ArchiveUpdateError.toolFailed(
        result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
    }
  }
}
