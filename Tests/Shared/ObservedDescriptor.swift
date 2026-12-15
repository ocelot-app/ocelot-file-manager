import Foundation

/// A descriptor whose closing a test can see: the read end of a pipe. Once
/// the code under test closes it, a write to the other end fails with EPIPE.
/// A descriptor's NUMBER proves nothing: any thread's next `open` takes a
/// freed number at once, and the number looks alive again.
final class ObservedDescriptor: Sendable {
  /// Hand this to the code under test.
  let descriptor: Int32
  private let writeEnd: Int32

  init() throws {
    var ends: [Int32] = [-1, -1]
    guard pipe(&ends) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    descriptor = ends[0]
    writeEnd = ends[1]
    // A write to a closed pipe must fail, not raise SIGPIPE or wait for room.
    _ = fcntl(writeEnd, F_SETNOSIGPIPE, 1)
    _ = fcntl(writeEnd, F_SETFL, O_NONBLOCK)
  }

  var isClosed: Bool {
    var byte: UInt8 = 0
    return write(writeEnd, &byte, 1) == -1 && errno == EPIPE
  }

  deinit {
    // Closed by the code under test: its number may be someone else's by now.
    if !isClosed { close(descriptor) }
    close(writeEnd)
  }
}
