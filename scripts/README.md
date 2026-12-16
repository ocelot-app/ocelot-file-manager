# scripts/

Manual measurement tools for the human, the checks that `make lint` runs,
and the updater's tools. Nothing here is built into the app. The fixture
scripts write only under `/tmp/ocelot*` and the probe only reads.

Three languages, each for one job: shell runs commands (git, xcodebuild,
codesign); Python reads text and JSON — the `python3` that comes with Xcode,
standard library only, started isolated (`-I`) by the script's first line;
Swift is for the two tools that need a system framework.

| Script | What it does |
|---|---|
| `grid-fixture.sh [root]` | Rebuilds a flat folder of 30 000 mixed files (3 000 real pictures cloned from system images, long/Cyrillic/emoji/decomposed names, empty pdf/zip/docx, 200 folders). Default root `/tmp/ocelot-grid`; `COUNT`, `IMAGES`, `FOLDERS` override the sizes. |
| `fs-churn.sh [--dir] [--mode] [--interval] [--duration]` | Changes that folder while Ocelot shows it, and samples `OcelotFM`'s CPU once a second (min/avg/max at the end). Modes: `mixed` (default), `create`, `append` (in-place growth, no entry added), `burst` (500 files appear and vanish every 5 s). Its own files are removed on exit. |
| `names-check.py [--message FILE]` | No third-party product names in the tree: every tracked file under Sources, Tests, PluginSDK, Pro, Resources, scripts and every document is matched against the patterns in `names-deny.txt` (`names-allow.txt` lists the few lines where a name IS the function, such as a path on disk). Part of `make lint`. `--message FILE` checks a commit message instead. |
| `check-docs.py` | Links in the documents: every relative link resolves. Part of `make lint` and of CI. |
| `hooks/commit-msg` | Refuses a commit whose message names a product from `names-deny.txt`. Install once per clone: `git config core.hooksPath scripts/hooks`. Pull requests run the same check in CI (`.github/workflows/names-check.yml`). |
| `update-feed.swift COMMAND …` | The update feed's signing tool (`xcrun swift -suppress-warnings scripts/update-feed.swift`). `new-key NAME` makes an Ed25519 key, keeps it in the login Keychain so that every use asks for the login password, and prints the public half for `Sources/Services/Update/UpdateKeys.swift`; `public-key`, `export-key` (prints the private key, for the offline copy), `import-key` (reads it from standard input), `delete-key`; `make` writes a signed feed for an archive; `verify --feed FILE --public-key KEY…` checks one. `new-key-file FILE` and `--key-file` keep a key in a plain file: for trying the updater, never for a release. |
| `update-selftest.sh [--headless \| --relaunch]` | Tries the updater on a development build without a server or a certificate: copies the build to `/tmp/ocelot-update-test` as "installed", publishes a second copy as version 99.0.0 into a local feed signed with a throw-away key, and opens the installed copy pointed at it (then: Check for Updates… ▸ Install and Relaunch). `--headless` lets the copy check, download, verify and install by itself and compares the versions; `--relaunch` lets it go the user's way (Check for Updates…, the window, Install and Relaunch) and checks that the old process quits, a new one comes up in the new version and the previous version is removed, then quits the new one by its process id. Other running copies of Ocelot are left alone. Debug builds only read a feed from the environment. |
| `bundle-changelog.sh NAME` | Build phase of the app: copies the changelog the Makefile names (`OCELOT_CHANGELOG`, `CHANGELOG.md` by default) into the bundle as `CHANGELOG.md`, for What's New. No name or no file stops the build. |
| `stamp-build-date.sh` | Build phase of the app, after the build and before the signature: writes today's date in UTC into the built Info.plist as `OcelotBuildDate`, which the About box shows after the version. |
| `sync-strings.sh [--check] OBJECTS_DIR [MODULE_CATALOG]` | `make strings`: writes the strings the compiler found in the last build into the String Catalogs (`xcstringstool sync`), each table into the catalog of its name. Stops when a source of the closed module writes into a table other than its own, which would put its text into the public catalog. `--check` only does that check (`make strings-check`). |
| `check-strings.swift [--strict] [--verbose] OBJECTS_DIR CATALOG…` | `make strings-check`, part of `make check`: every translation keeps the English placeholders, has the plural forms its language needs, and fits its control — measured with the system font, no window, against the room the fixed-width controls have in the code. Prints only what is wrong. `--strict` (`STRICT=1`, a release) also fails on keys not translated yet; `--verbose` adds labels much longer than the English as hints. |
| `check-test-leftovers.sh STAMP` | `make test`, after the tests: fails when the run left preference files in `~/Library/Preferences` (a test's defaults domain must be a file in its temp folder; a named suite leaves a plist there for good). Reads only. |
| `import-translations.py LANG FILE CATALOG…` | Writes one language from a JSON file (English text → translation, or plural forms) into the catalogs as `needs_review`; never overwrites a string a person marked `translated`. |
| `compare-apple-terms.py LANG CATALOG…` | Lists the keys whose translation differs from the word Finder or AppKit uses for the same English text on this Mac (read only): a list to judge, not a failure. |
| `kqueue-probe.swift <folder> [seconds] [--subfolders]` | `xcrun swift scripts/kqueue-probe.swift …`: watches a folder (and with `--subfolders` its subfolders) via kqueue and prints every event with a timestamp and the time `open(2)` took. Used on network shares, with changes made **from another computer**: changes made on this Mac say nothing about what a server reports. |

## Grid and gallery check (≈ 10 min)

1. `scripts/grid-fixture.sh` (about a minute), then `make run` and open
   `/tmp/ocelot-grid`. Note the first-paint time in List, then switch to Grid.
2. Grid: scroll top to bottom with the scrollbar and with the trackpad;
   End / Home; ⌘A and drag the selection onto another folder (cancel the
   drop); plain arrows ↑↓←→; change the icon size.
3. Gallery: hold → for ~100 files; then click a file far down the strip.
4. In a terminal, `scripts/fs-churn.sh` (mixed, 120 s) with the Grid
   visible, scrolled to the middle: does the scroll position hold, does
   anything flicker, what is the average CPU? Repeat with `--mode burst`
   and `--mode append` (sizes and dates must update in List view too).
5. Same churn with the List view for comparison: the List is AppKit
   (`FileTableView`), so its numbers are the baseline the Grid is held to.
