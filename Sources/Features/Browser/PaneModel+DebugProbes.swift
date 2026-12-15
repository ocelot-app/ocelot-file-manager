#if DEBUG
  import Foundation

  /// Headless verification hooks, armed from `PaneModel.init` for the pane that
  /// matches `-OcelotStartPath`. Nothing here exists in release builds.
  ///
  /// - `-OcelotViewMode gallery`: start in that view.
  /// - `-OcelotSelectAfter 3`: programmatic click on the first item (render-latency probe).
  /// - `-OcelotNewTabAfter 3`: open a tab and close it again (NSViewRepresentable teardown).
  /// - `-OcelotCloseWindowAfter 4`: close every window (root NSHostingView teardown).
  /// - `-OcelotSearchText "*.pdf" [-OcelotSearchField contents]`: run the search, print the outcome.
  extension PaneModel {
    /// Teardown probes arm once per process: new tabs at the same folder would re-arm them forever.
    nonisolated(unsafe) private static var teardownProbesArmed = false

    static func installDebugProbes(on pane: PaneModel, startURL: URL) {
      DebugProbes.log(
        "OcelotHook pane=\(startURL.path) start=\(DebugProbes.startPath?.path ?? "-")")
      guard let start = DebugProbes.startPath, start.path == startURL.standardizedFileURL.path
      else { return }
      DebugProbes.log("OcelotHook armed inArchive=\(ArchiveURL.isArchiveURL(start))")

      if let raw = DebugProbes.string("OcelotViewMode"), let mode = ViewMode(rawValue: raw) {
        pane.setViewMode(mode)
      }
      armSelectionProbe(on: pane)
      if !teardownProbesArmed {
        teardownProbesArmed = true
        armCloseWindowProbe()
        armNewTabProbe(on: pane, startURL: startURL)
      }
      armSearchProbe(on: pane)
    }

    private static func armSelectionProbe(on pane: PaneModel) {
      let selectAfter = DebugProbes.seconds("OcelotSelectAfter")
      guard selectAfter > 0 else { return }
      Task { [weak pane] in
        try? await Task.sleep(for: .seconds(selectAfter))
        guard let pane, let first = pane.items.first else { return }
        pane.cellClicked(first, onName: false)
        try? await Task.sleep(for: .seconds(2))
        guard let second = pane.items.dropFirst().first else { return }
        pane.cellClicked(second, onName: false)
      }
    }

    private static func armCloseWindowProbe() {
      let closeAfter = DebugProbes.seconds("OcelotCloseWindowAfter")
      guard closeAfter > 0 else { return }
      Task {
        try? await Task.sleep(for: .seconds(closeAfter))
        DebugProbes.log("OcelotTeardownProbe closing windows")
        WindowService.closeAllWindows()
        try? await Task.sleep(for: .seconds(2))
        DebugProbes.log("OcelotTeardownProbe survived window close")
      }
    }

    private static func armNewTabProbe(on pane: PaneModel, startURL: URL) {
      let newTabAfter = DebugProbes.seconds("OcelotNewTabAfter")
      guard newTabAfter > 0 else { return }
      DebugProbes.log("OcelotTeardownProbe armed for \(startURL.path)")
      Task { [weak pane] in
        try? await Task.sleep(for: .seconds(newTabAfter))
        guard let pane else {
          DebugProbes.log("OcelotTeardownProbe pane gone")
          return
        }
        guard let window = pane.window else {
          DebugProbes.log("OcelotTeardownProbe no window")
          return
        }
        DebugProbes.log(
          "OcelotTeardownProbe opening tab (tabs=\(window.tabs.count), mode=\(pane.viewMode))")
        let tab = window.newTab(startingAt: pane.currentURL)
        try? await Task.sleep(for: .seconds(2))
        DebugProbes.log("OcelotTeardownProbe closing tab")
        window.close(tab)
        try? await Task.sleep(for: .seconds(2))
        DebugProbes.log("OcelotTeardownProbe survived")
      }
    }

    private static func armSearchProbe(on pane: PaneModel) {
      guard let text = DebugProbes.string("OcelotSearchText") else { return }
      Task { [weak pane] in
        try? await Task.sleep(for: .seconds(1))
        if let raw = DebugProbes.string("OcelotSearchField"), let field = SearchField(rawValue: raw)
        {
          pane?.searchFilters.field = field
        }
        pane?.searchText = text
        try? await Task.sleep(for: .seconds(4))
        guard let pane else { return }
        let sources = pane.items.prefix(8).map {
          "\($0.name):\(pane.matchSource(for: $0)?.rawValue ?? "-")"
        }
        FileHandle.standardError.write(
          Data(
            ("OcelotSearch[\(text)] at=\(pane.currentURL.path) running=\(pane.isSearchRunning) results=\(pane.searchResults.count) "
              + "items=\(pane.items.count) error=\(pane.alertMessage ?? "-") names=\(sources)\n")
              .utf8))
      }
    }
  }
#endif
