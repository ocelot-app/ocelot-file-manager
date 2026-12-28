# Architecture

Ocelot File Manager is a macOS app in Swift: SwiftUI for the views, AppKit
where SwiftUI falls short (the list is an `NSTableView`), Apple frameworks
only. The code is in layers that may import only what is below them; the
test targets compile the lower layers without the app, which enforces the
rule at build time.

| Layer | Folder | Role | May import |
|---|---|---|---|
| Engine | `Sources/Engine` | File-system logic: listing, sorting, copy and move with conflicts, undo, watchers, search, archives, folder sizes, permissions, links, the remote clients, SQLite stores | Foundation, UniformTypeIdentifiers, Compression, CommonCrypto, zlib (CRC-32, the end of a gzip stream), SQLite3 |
| Extension seams | `Sources/Engine/Extension` | Data and protocols the rest builds on: `FileSystemProvider` and `ProviderRegistry`, `CommandDescriptor` and `AvailabilityRule`, `ColumnSpec`, `PluginManifest`, the RPC framing | Foundation |
| PluginHost | `Sources/PluginHost` | The plugin catalog, the JavaScript runtime, the process runtime, the permission-checked host API, the sandbox profile, the watchdog | Engine, JavaScriptCore |
| Services | `Sources/Services` | Thin adapters to AppKit, Quick Look and FSEvents: icons, thumbnails, the pasteboard, the workspace, tags, mounts; for the updater, the feed's signature and the system's code-signature check (`Sources/Services/Update`) | Engine, AppKit, Security; CryptoKit under `Update` only |
| Features | `Sources/Features` | SwiftUI views and `@MainActor @Observable` view-models: browser, sidebar, tabs, search, operations, properties, settings, servers | the layers above, SwiftUI |
| App | `Sources/App` | The entry point, `CommandRegistry`, the menu bar, AppleScript, Shortcuts, the Services menu | everything |
| MCP helper | `Tools/ocelot-mcp` | The MCP server an AI assistant starts over stdio, copied into the app's `Contents/MacOS`; it reaches the app through a private Apple Event (`Sources/Engine/Automation`) | Foundation |
| PluginSDK | `PluginSDK/` | Demo plugins, outside `Sources/` so that nothing of them is compiled into the app | — |

A closed Pro module, kept in a separate repository, is compiled into the
app when it is present next to the core. The core never names a type from
it; the module reaches the core only through a few seams (`ProExtensions`,
`CommandRegistry`, `ProviderRegistry`, `PaneModel`). A build without it is
the Lite edition.

## The seams

**Providers.** A pane never touches `FileManager`. It asks
`ProviderRegistry` for the provider of its folder's URL scheme: `file` for
the local disk, `archive` for the inside of an archive (read-only: the one
change, a file opened there and saved, goes through `ArchiveUpdater`), and the
remote schemes for WebDAV and S3 servers. Listing, copying, renaming and
watching go through the provider, so a view works the same on all of them.
A `FileItem` is identified by its path within its provider; after a rename
or move the pane re-selects the new path explicitly.

**Commands.** Everything a user can trigger is a `CommandDescriptor` in
`CommandRegistry`: built-ins register closures, plugin commands dispatch to
their runtime. Menus, context menus, the Plugins menu and the tab menu are
rendered from the registry; whether an item is enabled comes from its
declarative `AvailabilityRule`, evaluated by the app, never by a call into
a plugin. Keyboard shortcuts of built-ins live in one table
(`BuiltinShortcut.table`), which binds the menus, prints the tooltips and
generates the shortcut page of the user guide.

**Operations.** `ConflictScanner` walks the sources before anything is
touched: it finds name clashes, refuses a move into the item's own
descendant and remembers a fingerprint of every item a Replace would
trash. `OperationEngine` then runs the plan with progress and cancellation,
and records what it created and what it moved to the Trash. `UndoStack`
turns each operation into one undo step that trusts those records only
while they still describe what is on disk.

**Watching.** Each shown folder has a `DirectoryWatcher` (a kqueue
descriptor); the sidebar tree keeps its watchers in a bounded pool. One
FSEvents stream on the whole disk keeps the cache of folder sizes fresh,
also for changes made while the app was not running. Network volumes send
no events, so they are polled, cheaply, and only while the window is
visible.

**Plugins.** Plugin code never runs in the app's process, except scripts in
the JavaScript runtime's own context. Process plugins and every tool a
script spawns run under a sandbox profile written per plugin. Every entry
point of the host API checks the manifest's permissions first. The design
and its reasons are in [PLUGINS.md](PLUGINS.md); the guide for plugin
authors is in [docs/plugins](docs/plugins/README.md).

## Invariants worth knowing

- The main thread never waits on the file system or on a plugin: directory
  listing, thumbnails, copying and searching run in the Engine as `async`
  functions or actors; every plugin call has a timeout.
- Every async result that can arrive late is guarded by a generation
  counter or a one-shot gate; every stored task is cancelled when its owner
  goes away.
- Replace trashes only the item the conflict sheet showed. A copy is made
  whole beside that item first; a move within one volume sets the item aside
  and puts it back when the new one does not come. Undo trashes a created
  item only while it is still the item that was created.
- An archive is never changed in place: the new one is built beside it,
  checked against the old one, and renamed over it.
- A URL kept in a record is kept as the caller gave it; standardizing it
  would give one file two spellings before and after a move.
- Links are never followed blindly: a link to a folder is entered at the
  link's own path; walks for search, sizes and copy counting never descend
  into links; every lookup stops at network mounts.
- Every input that crosses a trust boundary is validated and size-capped
  before use: manifests, pasteboards, archive entries, server replies,
  user text turned into predicates.
- The app replaces itself only after three checks, each of which stops the
  update alone: the feed's signature, the archive's SHA-256 against that
  feed, and the new app's code signature (the running copy's developer,
  notarized). The updater lives in the `Update` folders of Engine, Services,
  Features and App, and `make … SELF_UPDATE=0` builds the app without them.

## Tests

`Tests/EngineTests` and `Tests/PluginHostTests` are compiled with their
layer only. `Tests/FeaturesTests` drives `PaneModel`, the operation center,
undo, the session and the command registry headlessly against temporary
folders, through `PaneHarness`. Classes that measure real delays run one at
a time after the parallel batch; load tests run only on request
(`make test-highload`).
