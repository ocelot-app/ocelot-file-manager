import XCTest

/// Full Disk Access on the first launch: the shared probe, folder sizes that
/// wait for the access unless the user chose otherwise, and the welcome
/// window that opens by itself only once.
@MainActor
final class DiskAccessTests: XCTestCase {
  private var harness: PaneHarness!
  override func setUpWithError() throws { harness = try PaneHarness() }
  override func tearDown() { harness.tearDown() }

  private func monitor(_ granted: Flag) -> DiskAccessMonitor {
    DiskAccessMonitor(probe: { granted.value }, observesActivation: false)
  }

  // MARK: The probe

  func testTheMonitorReportsChangesOnly() async {
    let granted = Flag(false)
    let access = monitor(granted)
    var changes: [Bool] = []
    access.onChange = { changes.append($0) }
    XCTAssertNil(access.hasFullDiskAccess, "no answer before the first probe")
    await access.refresh()
    await access.refresh()
    granted.value = true
    await access.refresh()
    XCTAssertEqual(access.hasFullDiskAccess, true)
    XCTAssertEqual(changes, [false, true], "an unchanged answer is not reported again")
  }

  /// Activating the app twice quickly starts two probes: the older one must
  /// not overwrite the newer answer when it lands last.
  func testALateProbeFromAnEarlierActivationIsDropped() async {
    let probe = ScriptedProbe([(answer: true, delay: 0.3), (answer: false, delay: 0)])
    let access = DiskAccessMonitor(probe: { probe.next() }, observesActivation: false)
    async let slow = access.refresh()
    try? await Task.sleep(for: .milliseconds(50))
    let fast = await access.refresh()
    XCTAssertFalse(fast)
    _ = await slow
    XCTAssertEqual(access.hasFullDiskAccess, false, "the newer probe's answer stands")
  }

  func testTheMonitorProbesAgainWhenTheAppBecomesActive() async {
    let granted = Flag(false)
    let access = DiskAccessMonitor(probe: { granted.value }, observesActivation: true)
    defer { access.retire() }
    await access.refresh()
    granted.value = true
    NotificationCenter.default.post(name: AppLifecycle.didBecomeActive, object: nil)
    let updated = await waitUntil { access.hasFullDiskAccess == true }
    XCTAssertTrue(updated, "granting the access in System Settings needs no relaunch of Ocelot")
  }

  // MARK: Folder sizes

  func testSizesNeedTheAccessWhateverTheUserChose() {
    XCTAssertFalse(FolderSizeSwitch.isEnabled(userChoice: nil, hasFullDiskAccess: nil))
    XCTAssertFalse(FolderSizeSwitch.isEnabled(userChoice: nil, hasFullDiskAccess: false))
    XCTAssertTrue(FolderSizeSwitch.isEnabled(userChoice: nil, hasFullDiskAccess: true))
    XCTAssertFalse(FolderSizeSwitch.isEnabled(userChoice: true, hasFullDiskAccess: nil))
    XCTAssertFalse(FolderSizeSwitch.isEnabled(userChoice: true, hasFullDiskAccess: false))
    XCTAssertTrue(FolderSizeSwitch.isEnabled(userChoice: true, hasFullDiskAccess: true))
    XCTAssertFalse(FolderSizeSwitch.isEnabled(userChoice: false, hasFullDiskAccess: true))
  }

  func testTheSettingIsUnsetUntilTheUserFlipsIt() {
    XCTAssertNil(AppSettings.backgroundFolderSizes, "a fresh install made no choice")
    AppSettings.backgroundFolderSizes = false
    XCTAssertEqual(AppSettings.backgroundFolderSizes, false)
    AppSettings.backgroundFolderSizes = nil
    XCTAssertNil(harness.settings.object(forKey: AppSettings.Key.backgroundFolderSizes))
  }

  func testGrantedAccessStartsTheWalksOfTheFoldersOnScreen() async throws {
    let folder = try harness.dir("a")
    try harness.file("payload", in: folder, bytes: 2_000)
    let granted = Flag(false)
    let access = monitor(granted)
    let sizeSwitch = FolderSizeSwitch(sizes: harness.sizes, access: access, userChoice: { nil })
    access.onChange = { _ in sizeSwitch.update() }
    await access.refresh()
    sizeSwitch.update()
    XCTAssertFalse(harness.sizes.backgroundEnabled)
    XCTAssertTrue(harness.sizes.waitsForDiskAccess)

    let pane = await harness.pane()
    pane.visibleItemsChanged(pane.items)
    try? await Task.sleep(for: .milliseconds(300))
    XCTAssertEqual(harness.sizes.walksStarted, 0, "no access, no walks: no privacy questions")
    XCTAssertNotNil(pane.folderSizesHint, "the Size header says why it shows dashes")

    // Only the start of the walk is checked: the walk runs at background
    // priority, which a busy machine holds back for many seconds, so waiting
    // for its number would time out. FolderSizesTests show a finished walk's
    // number, one class at a time.
    granted.value = true
    await access.refresh()
    XCTAssertTrue(harness.sizes.backgroundEnabled)
    XCTAssertNil(pane.folderSizesHint)
    XCTAssertEqual(harness.sizes.walksStarted, 1, "the folder already on screen is measured")

    granted.value = false
    await access.refresh()
    XCTAssertFalse(harness.sizes.backgroundEnabled)
    XCTAssertFalse(harness.sizes.isComputing(folder.path), "access taken back: the walk stops")
  }

  func testTheUsersChoiceWaitsForTheAccess() async {
    let granted = Flag(false)
    let access = monitor(granted)
    await access.refresh()
    var choice: Bool? = true
    let sizeSwitch = FolderSizeSwitch(sizes: harness.sizes, access: access, userChoice: { choice })
    sizeSwitch.update()
    XCTAssertFalse(harness.sizes.backgroundEnabled, "switched on earlier, but no access")
    XCTAssertTrue(harness.sizes.waitsForDiskAccess, "the Size header says what is missing")
    granted.value = true
    await access.refresh()
    sizeSwitch.update()
    XCTAssertTrue(harness.sizes.backgroundEnabled, "the kept choice applies")
    XCTAssertFalse(harness.sizes.waitsForDiskAccess)
    choice = false
    sizeSwitch.update()
    XCTAssertFalse(harness.sizes.backgroundEnabled)
    XCTAssertFalse(harness.sizes.waitsForDiskAccess, "off by the user's own choice")
    granted.value = false
    await access.refresh()
    sizeSwitch.update()
    XCTAssertFalse(harness.sizes.waitsForDiskAccess, "the access would not turn them on")
  }

  // MARK: The welcome window

  func testTheWelcomeOpensAtEveryLaunchUntilHidden() async {
    var hidden = false
    var opened = 0
    let gate = WelcomeGate(access: monitor(Flag(false)), isHidden: { hidden })
    await gate.showIfDue { opened += 1 }
    await gate.showIfDue { opened += 1 }
    XCTAssertEqual(opened, 1, "a second window of the same launch does not open it again")

    let nextLaunch = WelcomeGate(access: monitor(Flag(false)), isHidden: { hidden })
    await nextLaunch.showIfDue { opened += 1 }
    XCTAssertEqual(opened, 2, "Not Now closes it for one launch only")

    hidden = true  // "Don't show this again"
    let afterThat = WelcomeGate(access: monitor(Flag(false)), isHidden: { hidden })
    await afterThat.showIfDue { opened += 1 }
    XCTAssertEqual(opened, 2)
  }

  /// Help ▸ Welcome to Ocelot with no window open: the window it opens
  /// shows the sheet even when the access is there and the box is ticked.
  func testHelpWithoutAWindowShowsTheSheetOnTheNextOne() async {
    var opened = 0
    let gate = WelcomeGate(access: monitor(Flag(true)), isHidden: { true })
    gate.showOnNextWindow()
    await gate.showIfDue { opened += 1 }
    XCTAssertEqual(opened, 1)
    await gate.showIfDue { opened += 1 }
    XCTAssertEqual(opened, 1, "asked once, shown once")
  }

  func testTheWelcomeStaysClosedWhenTheAccessIsThere() async {
    var opened = 0
    let gate = WelcomeGate(access: monitor(Flag(true)), isHidden: { false })
    await gate.showIfDue { opened += 1 }
    XCTAssertEqual(opened, 0, "nothing to ask for")
  }

  func testHelpOpensTheWelcomeWhateverTheFlag() {
    AppSettings.welcomeHidden = true
    let opener = WindowOpener()
    var opened = 0
    opener.openWelcome = { opened += 1 }
    let registry = CommandRegistry()
    registry.registerAppMenu(windowOpener: opener, openLink: { _ in })
    registry.performAppAction(.welcome)
    XCTAssertEqual(opened, 1)
    XCTAssertEqual(registry.title(for: .welcome), "Welcome to Ocelot")
  }
}

/// Answers in order, each after its delay (seconds), from a background thread.
private final class ScriptedProbe: @unchecked Sendable {
  private let lock = NSLock()
  // Guarded by `lock`.
  private var script: [(answer: Bool, delay: TimeInterval)]

  init(_ script: [(answer: Bool, delay: TimeInterval)]) { self.script = script }

  func next() -> Bool {
    lock.lock()
    let step = script.isEmpty ? (answer: false, delay: 0) : script.removeFirst()
    lock.unlock()
    Thread.sleep(forTimeInterval: step.delay)
    return step.answer
  }
}
