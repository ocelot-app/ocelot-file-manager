import XCTest

/// An entry that grows past its listed size stops before the startup disk
/// is full; elsewhere it may grow until the disk itself says no. The system
/// tool that extracts 7z and rar writes only in the folder it was given.
final class StartupDiskReserveTests: XCTestCase {
  var sandbox: Sandbox!
  override func setUpWithError() throws { sandbox = try Sandbox() }
  override func tearDown() { sandbox.tearDown() }

  /// Counts the free-space questions, which arrive from the writing thread.
  private final class Asked: @unchecked Sendable {
    private let lock = NSLock()
    // Guarded by `lock`.
    private var value = 0
    func add() {
      lock.lock()
      value += 1
      lock.unlock()
    }
    var count: Int {
      lock.lock()
      defer { lock.unlock() }
      return value
    }
  }

  private func reserve(
    free: Int64?, onStartupDisk: Bool, asked: Asked = Asked()
  ) -> StartupDiskReserve {
    StartupDiskReserve(
      bytes: 100, checkInterval: 4,
      free: { _ in
        asked.add()
        return free
      },
      isOnStartupDisk: { _ in onStartupDisk })
  }

  private func sink(_ reserve: StartupDiskReserve) throws -> ExtractionSink {
    try ExtractionSink(
      destination: sandbox.root.appendingPathComponent("out-\(UUID().uuidString)"),
      declaredSize: 10, wrappingEvery: 16, upTo: 100, reserve: reserve)
  }

  // MARK: The extraction sink

  func testGrowthPastTheListedSizeStopsAtTheStartupDisksReserve() throws {
    let asked = Asked()
    var sink = try sink(reserve(free: 50, onStartupDisk: true, asked: asked))
    try sink.write(Data(count: 10))
    XCTAssertEqual(asked.count, 0, "the listed size is written without asking")
    XCTAssertThrowsError(try sink.write(Data(count: 1))) { error in
      XCTAssertEqual(error as? ArchiveReadError, .wouldFillStartupDisk)
    }
  }

  func testGrowthGoesOnElsewhereOrWithRoomToSpare() throws {
    let reserves = [
      reserve(free: 50, onStartupDisk: false),
      reserve(free: 1_000, onStartupDisk: true),
      reserve(free: nil, onStartupDisk: true),
    ]
    for reserve in reserves {
      var sink = try sink(reserve)
      try sink.write(Data(count: 26))
      XCTAssertNoThrow(try sink.closeCheckingSize(), "the listed size plus one wrap")
    }
  }

  func testGrowthIsCheckedOncePerInterval() throws {
    let asked = Asked()
    var sink = try sink(reserve(free: 1_000, onStartupDisk: true, asked: asked))
    for _ in 0..<26 { try sink.write(Data(count: 1)) }
    XCTAssertEqual(asked.count, 4, "16 bytes past the listed size, a check every 4")
  }

  // MARK: A tool that writes on its own

  func testAToolIsStoppedOnlyPastItsListedSizeAndAtTheReserve() {
    let url = sandbox.root
    let low = reserve(free: 80, onStartupDisk: true)
    XCTAssertTrue(low.stopsTool(declared: 100, freeBefore: 500, at: url), "wrote 420 for 100")
    XCTAssertFalse(low.stopsTool(declared: 500, freeBefore: 500, at: url), "wrote what it listed")
    XCTAssertFalse(low.stopsTool(declared: 100, freeBefore: nil, at: url), "disk does not say")
    let elsewhere = reserve(free: 80, onStartupDisk: false)
    XCTAssertFalse(elsewhere.stopsTool(declared: 100, freeBefore: 500, at: url))
    let roomy = reserve(free: 400, onStartupDisk: true)
    XCTAssertFalse(roomy.stopsTool(declared: 50, freeBefore: 500, at: url), "above the reserve")
  }

  // MARK: The system's answers

  func testTheTemporaryFolderIsOnTheStartupDiskAndDevicesAreNot() {
    let notYetWritten = sandbox.root.appendingPathComponent("later/file.bin")
    XCTAssertTrue(StartupDiskReserve.onStartupDisk(notYetWritten))
    XCTAssertFalse(StartupDiskReserve.onStartupDisk(URL(fileURLWithPath: "/dev/null")))
    XCTAssertGreaterThan(StartupDiskReserve.freeBytes(at: notYetWritten) ?? 0, 0)
  }

  // MARK: Confinement

  func testTheArchiveToolWritesOnlyInItsFolder() throws {
    try XCTSkipUnless(
      FileManager.default.isExecutableFile(atPath: ArchiveToolSandbox.launcher),
      "no sandbox launcher on this system")
    let inside = try sandbox.dir("inside")
    let outside = try sandbox.dir("outside")
    func touch(_ file: URL, writable: URL?) throws -> Int32 {
      let command = try ArchiveToolSandbox.command(
        "/usr/bin/touch", arguments: [file.path], writable: writable)
      return try ToolRunner.run(command.executable, arguments: command.arguments).status
    }
    let allowed = inside.appendingPathComponent("a")
    XCTAssertEqual(try touch(allowed, writable: inside), 0)
    XCTAssertTrue(sandbox.exists(allowed))
    let escaped = outside.appendingPathComponent("b")
    XCTAssertNotEqual(try touch(escaped, writable: inside), 0)
    XCTAssertFalse(sandbox.exists(escaped), "outside the folder it was given")
    let anywhere = inside.appendingPathComponent("c")
    XCTAssertNotEqual(try touch(anywhere, writable: nil), 0)
    XCTAssertFalse(sandbox.exists(anywhere), "a listing writes no files at all")
  }
}
