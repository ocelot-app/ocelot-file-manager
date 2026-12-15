#if DEBUG
  import AppKit

  /// `-OcelotScriptingProbe <scripts file>` (with `-OcelotStartPath` on a
  /// fixture folder): runs each AppleScript of the file (scripts separated by
  /// a line `---`) inside the app, against `current application`, and prints
  /// one `OcelotScript` result per script to stderr; then the MCP helper's
  /// request for each read-only tool, as the endpoint answers it. Events the
  /// app sends itself need no Automation consent, so the dictionary is
  /// checked without macOS asking anything. A command that waits (reveal,
  /// make) cannot answer a script running on the main thread: wrap it in
  /// `ignoring application responses` and check its effect in the next script.
  @MainActor
  enum ScriptingProbe {
    /// Long enough for the first window and its first listing to land.
    private static let startDelay: Duration = .seconds(3)
    /// Commands that suspend (reveal, make) finish within this.
    private static let settle: Duration = .milliseconds(500)
    private static let separator = "\n---\n"
    /// The AI-assistants switch, on, in a temp folder: the probe checks the
    /// tools, not the user's own setting.
    private static let access = AutomationAccessStore(
      dataFolder: FileManager.default.temporaryDirectory.appendingPathComponent(
        "OcelotScriptingProbe-\(UUID().uuidString)"))

    static func arm() {
      guard let path = DebugProbes.string("OcelotScriptingProbe") else { return }
      Task {
        try? await Task.sleep(for: startDelay)
        let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        for source in text.components(separatedBy: separator) where !isBlank(source) {
          run(source)
          try? await Task.sleep(for: settle)
        }
        for tool in AutomationTool.allCases where tool.isReadOnly {
          await answerPrivateEvent(tool)
        }
        log("done")
      }
    }

    private static func run(_ source: String) {
      var error: NSDictionary?
      let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
      let shown = source.replacingOccurrences(of: "\n", with: " ⏎ ")
      if let error {
        let number = error[NSAppleScript.errorNumber] ?? ""
        let message = error[NSAppleScript.errorMessage] ?? ""
        log("\(shown)\n  ERROR \(number) \(message)")
      } else {
        log("\(shown)\n  → \(result.map(describe) ?? "nothing")")
      }
    }

    private static func answerPrivateEvent(_ tool: AutomationTool) async {
      let line: String
      do {
        let request = try AutomationRequest.parse(tool: tool.rawValue, arguments: nil)
        let event = try AutomationEvent.requestDescriptor(
          request, target: NSAppleEventDescriptor.currentProcess())
        try await access.setAllowed(true, generation: 1)  // a repeat is dropped: already on
        line = "\(await AutomationEndpoint.answer(event, access: access))"
      } catch {
        line = "ERROR \(error)"
      }
      log("private event \(tool.rawValue)\n  → \(line)")
    }

    private static func describe(_ descriptor: NSAppleEventDescriptor) -> String {
      String(describing: descriptor).replacingOccurrences(of: "\n", with: " ")
    }

    private static func isBlank(_ text: String) -> Bool {
      text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func log(_ text: String) {
      FileHandle.standardError.write(Data("OcelotScript \(text)\n".utf8))
    }
  }
#endif
