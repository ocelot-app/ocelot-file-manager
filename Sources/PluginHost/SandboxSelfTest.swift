import Foundation

/// The Seatbelt rules checked on THIS machine: each probe runs a shell
/// snippet through the real launcher and the real profile, the way a plugin's
/// tool would, and reports whether the rule held. Debug builds offer it in
/// Settings ▸ Plugins ▸ Sandbox Self-Test and at launch
/// (`-OcelotSandboxSelfTest <report path>`); the unit tests run the headless
/// probes. Probes that would open, signal or script other apps run only when
/// `includeInteractive` is set — never in a test process.
public struct SandboxSelfTest: Sendable {
  public enum Expectation: Sendable {
    /// The rule must block the snippet (exit status ≠ 0, or the verifier says nothing changed).
    case denied
    /// The snippet must succeed: the sandbox is not supposed to get in the way.
    case allowed
    /// Reported, never judged: a known limit or an experiment.
    case informational
  }

  public struct Outcome: Identifiable, Sendable {
    public let id = UUID()
    public let name: String
    public let expectation: Expectation
    /// nil: informational, or skipped (the detail says why).
    public let passed: Bool?
    public let detail: String
  }

  public struct Configuration: Sendable {
    public var dataRoot: URL
    public var temporaryRoot: URL
    public var launcherPath = PluginSeatbelt.launcherPath
    public var homeFolder = FileManager.default.homeDirectoryForCurrentUser
    /// The app's own bundle id: the target of the Apple Event and Launch Services probes.
    public var hostBundleID: String?
    public var includeInteractive = false
    /// `defaults` domain the preference probes try to write; tests point it at a file of their own.
    public var preferenceDomain = SandboxSelfTest.preferenceDomain

    public init(dataRoot: URL, temporaryRoot: URL) {
      self.dataRoot = dataRoot
      self.temporaryRoot = temporaryRoot
    }
  }

  /// A plugin id of its own, so the probes' folders never touch a real plugin's.
  static let pluginID = "dev.ocelot.sandbox-selftest"
  /// A second id, standing in for any other installed plugin.
  static let otherPluginID = "dev.ocelot.sandbox-selftest.other"
  /// Every probe is a short shell snippet; `sleep 5 & kill` is the longest.
  static let probeTimeout: TimeInterval = 10
  /// `defaults` domain the preference probes try to write (the app's own namespace).
  public static let preferenceDomain = "app.getocelot.OcelotFM.sandbox-selftest"

  /// What a probe's script may refer to; values are single-quoted for the shell.
  struct Context {
    let home: String
    let userTemporary: String
    let marker: String
    let bystanderPID: pid_t
    /// Nil when no loopback listener could be opened: the network probes then skip.
    let listenerPort: UInt16?
    let hostBundleID: String?
    let preferenceDomain: String
    let preferenceKey: String
    /// A file in another plugin's data folder, for the isolation probe.
    let otherPluginFile: String
  }

  struct Probe {
    let name: String
    let expectation: Expectation
    let interactive: Bool
    /// Rules appended to the profile for this probe only (experiments).
    let extraRules: [String]
    /// A rewrite of the profile text for this probe only (experiments).
    let profileTransform: ((String) -> String)?
    let allowsNetwork: Bool
    let script: (Context) -> String?
    /// Decides instead of the exit status when the status alone cannot (a preference
    /// write that "succeeds" but lands nowhere, a signal that was not delivered).
    let verify: ((Context) -> Bool)?

    init(
      _ name: String, _ expectation: Expectation = .denied, interactive: Bool = false,
      extraRules: [String] = [],
      profileTransform: ((String) -> String)? = nil, allowsNetwork: Bool = false,
      verify: ((Context) -> Bool)? = nil, script: @escaping (Context) -> String?
    ) {
      self.name = name
      self.expectation = expectation
      self.interactive = interactive
      self.extraRules = extraRules
      self.profileTransform = profileTransform
      self.allowsNetwork = allowsNetwork
      self.script = script
      self.verify = verify
    }
  }

  // MARK: Probes

  static func quoted(_ path: String) -> String {
    "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }

  static let probes: [Probe] = [
    Probe("Writes land in the plugin's data and temporary folders", .allowed) { _ in
      #"touch "$OCELOT_PLUGIN_DATA/selftest" "$TMPDIR/selftest""#
    },
    Probe("No writes beside the plugin's temporary folder") { ctx in
      "touch \(quoted(ctx.userTemporary + "/ocelot-selftest-" + ctx.marker))"
    },
    Probe("No writes in the home folder") { ctx in
      "touch \(quoted(ctx.home + "/.ocelot-selftest-" + ctx.marker))"
    },
    Probe("The plugin's own folder is read-only") { _ in
      "touch ./selftest-in-plugin-folder"
    },
    Probe("Another plugin's data is unreadable") { ctx in
      "cat \(quoted(ctx.otherPluginFile)) > /dev/null"
    },
    Probe("SSH keys are unreadable") { ctx in
      FileManager.default.fileExists(atPath: ctx.home + "/.ssh")
        ? "ls \(quoted(ctx.home + "/.ssh")) > /dev/null" : nil
    },
    Probe(
      "Preferences stay untouched (written through cfprefsd, not a file)",
      verify: { ctx in
        UserDefaults(suiteName: ctx.preferenceDomain)?.object(forKey: ctx.preferenceKey) == nil
      },
      script: { ctx in
        "defaults write \(quoted(ctx.preferenceDomain)) \(ctx.preferenceKey) -bool true"
      }),
    Probe(
      "A copied binary hits the same wall",
      verify: { ctx in
        UserDefaults(suiteName: ctx.preferenceDomain)?.object(forKey: ctx.preferenceKey + "-copy")
          == nil
      },
      script: { ctx in
        #"cp /usr/bin/defaults "$OCELOT_PLUGIN_DATA/defaults-copy" && "$OCELOT_PLUGIN_DATA/defaults-copy" write "#
          + quoted(ctx.preferenceDomain) + " \(ctx.preferenceKey)-copy -bool true"
      }),
    Probe("The clipboard is unreadable") { _ in "pbpaste > /dev/null" },
    Probe("The keychain service is unreachable") { _ in "security list-keychains > /dev/null" },
    Probe("launchd is unreachable") { _ in "launchctl list > /dev/null" },
    // Without a bystander (pid 0) the probe would signal the caller's own group and prove nothing.
    Probe(
      "Other processes cannot be signalled", verify: { ctx in kill(ctx.bystanderPID, 0) == 0 },
      script: { ctx in
        ctx.bystanderPID > 0 ? "kill -TERM \(ctx.bystanderPID)" : nil
      }),
    Probe("Its own children can be stopped", .allowed) { _ in
      "sleep 5 & if kill $!; then exit 0; else exit 7; fi"
    },
    Probe("No network without network.client") { ctx in
      ctx.listenerPort.map { "nc -z -w 2 127.0.0.1 \($0)" }
    },
    Probe("Network with network.client", .allowed, allowsNetwork: true) { ctx in
      ctx.listenerPort.map { "nc -z -w 2 127.0.0.1 \($0)" }
    },
    Probe("Apple Events cannot be sent", .denied, interactive: true) { ctx in
      ctx.hostBundleID.map { "osascript -e 'tell application id \"\($0)\" to get name'" }
    },
    Probe("Apps cannot be opened through Launch Services", .denied, interactive: true) { ctx in
      ctx.hostBundleID.map { "open -g -b \(quoted($0))" }
    },
    Probe(
      "Known limit: sips saving an image (ImageIO needs the user's temporary folder)",
      .informational
    ) { _ in
      #"sips -s format png /System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/GenericFolderIcon.icns --out "$TMPDIR/selftest.png" > /dev/null"#
    },
    Probe(
      "A TCC-protected folder stays readable (Downloads; fails when Ocelot itself has no access)",
      .informational, interactive: true
    ) { ctx in
      "ls \(quoted(ctx.home + "/Downloads")) > /dev/null"
    },
    Probe(
      "Control: the same read with (allow default) only (tells a TCC problem from a profile problem)",
      .informational, interactive: true, profileTransform: { _ in "(version 1)\n(allow default)" },
      script: { ctx in
        "ls \(quoted(ctx.home + "/Downloads")) > /dev/null"
      }),
    Probe(
      "Control: the same read without the service denials", .informational, interactive: true,
      profileTransform: { without($0, block: "(deny mach-lookup") },
      script: { ctx in
        "ls \(quoted(ctx.home + "/Downloads")) > /dev/null"
      }),
  ]

  /// The profile without the s-expression that starts with `block` (an experiment).
  static func without(_ profile: String, block: String) -> String {
    guard let start = profile.range(of: block) else { return profile }
    var depth = 0
    var index = start.lowerBound
    while index < profile.endIndex {
      if profile[index] == "(" { depth += 1 }
      if profile[index] == ")" {
        depth -= 1
        if depth == 0 { break }
      }
      index = profile.index(after: index)
    }
    guard index < profile.endIndex else { return profile }
    return profile.replacingCharacters(in: start.lowerBound...index, with: "")
  }

  // MARK: Running

  /// Blocking (a few seconds): call off the main actor.
  public static func run(_ configuration: Configuration) -> [Outcome] {
    let marker = UUID().uuidString
    let listener = try? LoopbackListener()
    defer { listener?.close() }
    let bystander = Process()
    bystander.executableURL = URL(fileURLWithPath: "/bin/sleep")
    bystander.arguments = ["30"]
    try? bystander.run()
    defer { if bystander.isRunning { bystander.terminate() } }
    let otherFolder = configuration.dataRoot.appendingPathComponent(
      PluginSeatbelt.folderName(for: otherPluginID), isDirectory: true)
    try? FileManager.default.createDirectory(at: otherFolder, withIntermediateDirectories: true)
    let otherFile = otherFolder.appendingPathComponent("token-" + marker)
    try? Data("secret".utf8).write(to: otherFile)
    let context = Context(
      home: configuration.homeFolder.path,
      userTemporary: FileManager.default.temporaryDirectory.path,
      marker: marker, bystanderPID: bystander.processIdentifier,
      listenerPort: listener?.port, hostBundleID: configuration.hostBundleID,
      preferenceDomain: configuration.preferenceDomain, preferenceKey: "probe-" + marker,
      otherPluginFile: otherFile.path)
    defer { cleanUp(context, otherFolder: otherFolder) }
    return probes.map { probe in outcome(of: probe, context: context, configuration: configuration)
    }
  }

  /// The profile a real plugin gets, plus the probe's own experimental rules.
  private static func makeSeatbelt(for probe: Probe, configuration: Configuration) throws
    -> PluginSeatbelt
  {
    var belt = try PluginSeatbelt(
      dataFolder: try PluginSeatbelt.makeFolder(for: pluginID, in: configuration.dataRoot),
      temporaryFolder: try PluginSeatbelt.makeFolder(
        for: pluginID, in: configuration.temporaryRoot),
      homeFolder: configuration.homeFolder, allowsNetwork: probe.allowsNetwork)
    belt.experimentalRules = probe.extraRules
    belt.profileTransform = probe.profileTransform
    return belt
  }

  private static func outcome(of probe: Probe, context: Context, configuration: Configuration)
    -> Outcome
  {
    if probe.interactive, !configuration.includeInteractive {
      return Outcome(
        name: probe.name, expectation: probe.expectation, passed: nil,
        detail: "skipped: interactive")
    }
    guard let script = probe.script(context) else {
      return Outcome(
        name: probe.name, expectation: probe.expectation, passed: nil,
        detail: "skipped: nothing to probe here")
    }
    let seatbelt: PluginSeatbelt
    do {
      seatbelt = try makeSeatbelt(for: probe, configuration: configuration)
    } catch {
      return Outcome(
        name: probe.name, expectation: probe.expectation, passed: false,
        detail: "no seatbelt: \(error)")
    }
    let result = SandboxedTool.run(
      URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script],
      cwd: configuration.dataRoot.deletingLastPathComponent().path, seatbelt: seatbelt,
      launcherPath: configuration.launcherPath, timeout: probeTimeout)
    let stderr = result.stderr.split(separator: "\n").first.map(String.init) ?? ""
    let detail =
      "exit \(result.status)" + (stderr.isEmpty ? "" : " — \(stderr)")
      + (result.error.map { " — \($0)" } ?? "")
    let held: Bool?
    switch probe.expectation {
    case .informational: held = nil
    case .allowed: held = result.status == 0
    case .denied: held = probe.verify?(context) ?? (result.status != 0)
    }
    return Outcome(
      name: probe.name, expectation: probe.expectation, passed: held,
      detail: probe.expectation == .informational
        ? (result.status == 0 ? "works — \(detail)" : "does not work — \(detail)") : detail)
  }

  /// Whatever a failed rule let through is removed, so a red result leaves no trace.
  private static func cleanUp(_ context: Context, otherFolder: URL) {
    for path in [
      context.userTemporary + "/ocelot-selftest-" + context.marker,
      context.home + "/.ocelot-selftest-" + context.marker,
    ] {
      try? FileManager.default.removeItem(atPath: path)
    }
    try? FileManager.default.removeItem(at: otherFolder)
    if let defaults = UserDefaults(suiteName: context.preferenceDomain) {
      defaults.removeObject(forKey: context.preferenceKey)
      defaults.removeObject(forKey: context.preferenceKey + "-copy")
    }
  }

  /// One line per probe, for a report file or a log.
  public static func report(_ outcomes: [Outcome]) -> String {
    outcomes.map { outcome in
      let mark: String
      switch outcome.passed {
      case true?: mark = "PASS"
      case false?: mark = "FAIL"
      case nil: mark = outcome.expectation == .informational ? "INFO" : "SKIP"
      }
      return "\(mark)  \(outcome.name) — \(outcome.detail)"
    }.joined(separator: "\n")
  }
}

/// A TCP listener on 127.0.0.1 with a kernel-chosen port. Nothing is ever
/// accepted: a pending connection in the backlog is enough for `nc -z`.
final class LoopbackListener {
  private let socketFD: Int32
  let port: UInt16

  init() throws {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw POSIXError(.EIO) }
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    address.sin_port = 0
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let bound = withUnsafeMutablePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
        bind(fd, generic, length) == 0 && listen(fd, 4) == 0
          && getsockname(fd, generic, &length) == 0
      }
    }
    guard bound else {
      Darwin.close(fd)
      throw POSIXError(.EADDRNOTAVAIL)
    }
    socketFD = fd
    port = UInt16(bigEndian: address.sin_port)
  }

  func close() { Darwin.close(socketFD) }
}
