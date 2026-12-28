# Contributing

Everyone who takes part follows the [Code of Conduct](CODE_OF_CONDUCT.md).

## What you need

A Mac with Apple silicon, Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen)
(`brew install xcodegen`). The Xcode project is generated from `project.yml`
and is not checked in: never edit `Ocelot.xcodeproj`; add a file under
`Sources/` or `Tests/` and run `make gen`. Everything else is driven by the
Makefile:

```bash
make gen        # regenerate the Xcode project (after any change to project.yml or a new file)
make build      # Debug build into ./DerivedData.noindex
make build CONFIG=Release   # as distributed: Release settings, hardened runtime
make run        # quit a running instance, rebuild, open the app
make test       # unit tests, no GUI (parallel processes; the timing-sensitive classes after them)
make test-highload   # the load tests only (speed at volume); not part of make check
make test-fuzz       # random copies and moves, checked for lost files; not part of make check
make format     # swift-format rewrites the Swift files in place
make lint       # swift-format --strict, the names check, the document links, the load-test list
make docs       # regenerate docs/user/shortcuts.md from the app's menu table
make check      # lint + gen + build + test — the definition of "it works"
make check SERIAL=1  # test classes one at a time, for a timing-sensitive test on a busy machine
```

Debug builds are signed ad hoc and are not sandboxed, so macOS asks once for
access to Desktop, Documents and Downloads. Their bundle id is
`app.getocelot.OcelotFM.debug`, so the answers and the settings are kept
apart from an installed release's; the data folder is shared. The process is named `OcelotFM`;
to stop it, `pkill -x OcelotFM`.

## Before you open a pull request

1. `make format`, then `make check` passes with no new warnings.
2. A user-visible change is described in the pull request: `CHANGELOG.md`
   is written per release.
3. A bug fix lands with the test that would have caught it. New code in
   Engine, PluginHost or Features ships with tests for the unhappy paths:
   symlinks where a folder is expected, vanished items, unreadable
   children, cancellation mid-flight, inputs at the size limits, hostile
   plugin output.
4. In your first pull request, add the agreement line from [CLA.md](CLA.md)
   to the description. The CLA lets your contribution ship in every
   build of the app; you keep your copyright.

One change per pull request. Commit messages: an imperative first line of
at most 72 characters, then a body with the decisions worth knowing.

## How the code is held

- **Layers.** [ARCHITECTURE.md](ARCHITECTURE.md) has the map. Engine
  compiles with Foundation and a few system frameworks only, no AppKit or
  SwiftUI; views never call FileManager; everything a user can trigger is
  a `CommandDescriptor` in `CommandRegistry`, and menus render from it.
  The test targets compile the lower layers without the app, which keeps
  the layers honest.
- **Style** is swift-format's on its default configuration, no house rules
  on top. `make lint` fails on any finding; what the tool cannot fix by
  itself (`forEach { }` → `for … in`) is fixed by hand.
- **Safety.** No `try!`, `as!` or force unwrap outside tests: file-system
  calls fail routinely. No file I/O on the main thread. Every input that
  crosses a trust boundary (a manifest, a pasteboard, an archive entry, a
  server reply) is validated and size-capped before use. Credentials never
  reach UserDefaults or logs.
- **Readable.** A function does one thing and fits on a screen; a file
  owns one concern (`PaneModel+<Concern>.swift`). Magic numbers are named
  constants with a one-line why. Comments explain why, never what.
- **Strings** live in the String Catalog `Resources/Localizable.xcstrings`:
  literal keys in view bodies, `String(localized:)` elsewhere with the
  interpolation inside the literal (`String(localized: "\(n) items")`,
  never concatenation); a count becomes a plural variation in the catalog.
  After adding or changing a string, `make strings` writes the new key into
  the catalog; commit it with the code. You need not translate it:
  `make check` counts untranslated keys and fails only on a translation
  that drops a placeholder, lacks a plural form or does not fit its
  control. Identifiers, paths, log lines, AppleScript terms, MCP tool texts
  and plugin manifests are never localized.
- **No third-party dependencies**, Apple frameworks only. **No UI tests**;
  the view-models are tested headlessly.
- **No third-party product names** in code, comments, UI strings, tests,
  fixtures, documents or commit messages: a design reason is written as
  the rule itself, never "as in <product>". Parts of macOS the app works
  with keep their names where they name the function ("Show in Finder",
  Finder tags, Keychain Access, Screen Sharing, AirDrop, iCloud Drive).
- **Names of the app.** "Ocelot File Manager" in full wherever a person
  meets the name outside the app; nothing is called "Ocelot SDK", "Ocelot
  API", "Ocelot Cloud" or "Ocelot Platform" — plugins are "plugins for
  Ocelot File Manager".

If you work with Claude Code or another coding agent, the repository's
`CLAUDE.md` carries these rules in full, with the pitfalls of macOS file
systems and the plugin host.

## Tests

XCTest, not Swift Testing. Test files mirror source file names
(`DirectoryLoaderTests.swift`). `Tests/EngineTests` and
`Tests/PluginHostTests` are compiled with their layer only, without the
app; `Tests/FeaturesTests` drives the view-models and app services
headlessly against temporary folders.

- Every test creates its own folder under the temporary directory and
  removes it in `tearDown`. No test reads or writes the user's folders,
  the general pasteboard or the Keychain, or depends on the network.
- Test classes run in parallel processes and share the defaults domain, so
  no test writes `UserDefaults.standard`: settings go through
  `PaneHarness.settings` or a suite removed in `tearDown`.
- Never wait on production delays: they are injectable; wait for the state
  with `waitUntil`, not a fixed sleep. A class that measures real delays
  goes into `TIMING_TESTS` in the Makefile; a class whose subject is speed
  at volume is named `…LoadTests` and goes into `HIGHLOAD_TESTS`.
- Case-insensitive volumes: a helper detects the volume mode, and tests
  that need one mode skip on the other.

## Documents

`docs/user/shortcuts.md` is generated: change the table or the generator
and run `make docs`. `make lint` checks that every relative link in the
documents resolves.
