# PLUGINS.md — Ocelot extensibility design (v2)

The design of the plugin system and the reasons behind it. The guide for
plugin authors is in [docs/plugins](docs/plugins/README.md); the demo
plugins are in [PluginSDK](PluginSDK/README.md).

Goal: third-party developers can extend Ocelot without recompiling it and
without being able to crash it, and what a plugin can reach is limited and
shown to the user first (§4).

---

## 1. Execution model — why not in-process bundles

Loading third-party `.bundle`/dylib code into Ocelot's process is rejected:

1. **Crash isolation.** A file manager mid-copy must not die because a plugin
   dereferenced nil. Out-of-process (or interpreted) code turns a plugin crash
   into a disabled plugin, not a lost operation.
2. **Trust.** The host will typically hold broad disk access (TCC grants, later
   possibly Full Disk Access). In-process code inherits *all* of it silently.
   Our model: a script gets only what the host hands it, item by item; a
   process runs under a sandbox profile (§4.1) that limits writes, the network
   and system services and leaves most reads open.
3. **Future distribution.** A notarized, hardened-runtime build refuses to load
   libraries signed by another Team ID unless library validation is disabled —
   which weakens the whole process. Separate processes and interpreters have no
   such conflict, so the dev-time design survives production signing unchanged.

Hence two tiers:

| Tier | Runtime | For | Phase |
|---|---|---|---|
| A | JavaScriptCore (`JSContext`, one per plugin, own serial queue) | commands, columns, badges, light integrations | 15–16 |
| B | External process, JSON-RPC over stdin/stdout (LSP-style framing) | heavy work: hashing, indexing, tools in other languages | 17 |

Tier B deliberately uses stdio JSON-RPC rather than XPC: no mach-service or
endpoint-transfer bootstrapping, trivially testable with fixtures, and the host
can actually `terminate()` a hung plugin (JS cannot be preempted — see §7).
Migrating tier B to XPC/ExtensionKit later changes the transport only; the
message schema and permission model stay.

## 2. Seams inside the app

- **`Engine/Extension/`** — pure data + protocols (Foundation/UTI only):
  `FileSystemProvider` + `ProviderRegistry` (resolve by URL scheme; `file` →
  `LocalFileSystemProvider` wrapping DirectoryLoader/FileOperations),
  `CommandDescriptor`/`AvailabilityRule`/`CommandContext`, `ColumnSpec`/
  `ColumnValue`, `PluginManifest`. The app itself is their first client:
  built-ins go through the same seams as plugins.
- **CommandRegistry** (`App/`) — every user-visible action is registered with a
  descriptor; menu bodies and context menus *render from the registry*.
  Built-in commands execute closures in-process; plugin commands dispatch to
  their runtime. Whether a command applies comes from `AvailabilityRule`
  (a context menu leaves out a command that does not, a menu-bar menu dims
  it), evaluated by the host in microseconds — **the host never calls into a
  plugin during menu validation** (a hung plugin must not hang right-click).
- **PaneModel → ProviderRegistry** — panes never touch FileManager directly;
  they resolve the provider for `currentURL`. Built-in providers: local files
  and archives (`ArchiveProvider`, scheme `archive`, read-only).
  Plugins cannot register providers in v1 (§5.1).

## 3. Discovery, manifest, lifecycle

Plugins live in `~/Library/Application Support/OcelotFM/Plugins/<id>/`
containing `manifest.json` plus `main.js` (tier A) or an executable (tier B).
A plugin is shared as a package: its folder as a zip named
`<name>.ocelotplugin` (`PluginPackage`), a type the app declares and owns,
so a double-click opens Settings ▸ Plugins with the package in the
installer; it is declared as plain data, not a zip archive, so nothing
that handles zips unpacks it first. Packages opened together wait their
turn (`PluginCatalog.requestInstall`).
Install Plugin… (Settings ▸ Plugins) takes a package, a folder or a zip: it is copied
or unpacked into a hidden staging folder inside Plugins (the scan skips
hidden names), checked there — links, devices, a password, more than
1 000 files, 64 MB or 16 levels refuse it; zip names that leave the folder
or name one file twice on a Mac refuse it too — and shown to the user with
its permissions. Confirming moves it into place with one rename, the
replaced version (same id, any case) into the Trash. Files keep only their
executable bit, and a zip's quarantine mark goes onto everything unpacked.

```json
{
  "id": "dev.example.git-status",
  "name": "Git Status",
  "version": "1.0.0",
  "runtime": "javascript",
  "hostAPI": { "min": "0.9", "max": "1" },
  "permissions": ["process.spawn:git"],
  "commands": [
    { "id": "gitstatus.refresh", "title": "Refresh Git Status",
      "placement": "contextMenu",
      "availability": { "minSelection": 0, "schemes": ["file"] } }
  ],
  "columns": [ { "id": "gitstatus.state", "title": "Git", "width": 56 } ],
  "entry": "main.js"
}
```

The manifest is the single source of truth for *contributions*: the host builds
menus, the Plugins menu and table columns without starting the plugin.
Activation is lazy — first actual command/column call. `hostAPI` is semver
range-matched at activation (handshake); mismatch → plugin shown as
"needs update", never loaded.

## 4. Permission model

Deny by default. The v1 host API surface is intentionally small:

- `selection.read` — receive selected paths/names in `CommandContext` (implied
  for commands with `minSelection ≥ 1`, explicit otherwise).
- `process.spawn:<tool>` — run exactly `<tool>`, found in `/usr/bin`, `/bin`,
  `/usr/sbin`, `/sbin`, `/usr/local/bin`, `/opt/homebrew/bin` in that order
  (never `$PATH`; a name is letters, digits, `.`, `_`, `+`, `-`, no leading
  `-`), args from the plugin, cwd = context directory (or one of the selected
  paths; at most 256 string arguments, anything else is refused with a
  strike), minimal environment (that fixed `PATH`, HOME, USER, LANG, LC_ALL,
  SHELL, `TMPDIR` = the plugin's temporary folder, `OCELOT_PLUGIN_DATA`),
  stdout and stderr capped at 1 MB each (the tool is stopped past the cap and
  the result says `truncated: true`), 8 s limit (inside a column provider,
  three quarters of the column's budget; past the limit the result says
  `error: "timed out after … s"`). **The tool
  runs under the plugin's Seatbelt profile (§4.1)**, as a tier-B child does,
  and so does everything the tool starts: a shell or an interpreter can do no
  more than the plugin. There is no unconfined path — without `sandbox-exec`
  the call fails. Settings ▸ Plugins marks tools that run any program (`sh`,
  `python3`, `osascript`, `find`, …) so the consent says what it grants.
- `file.readText` — read UTF-8 files **within the current selection only**,
  ≤ 1 MB.
- `openURL` — hand an http(s) or mailto URL of at most 2 048 characters to
  the default browser or mail app (no fetch API). The cap keeps a plugin
  without the network from carrying a file out as query parameters.
- `app.open:<bundle id>` (tier A) — `ocelot.openInApp(bundleID,
  folder)` opens the context directory or a selected folder in that app
  (Terminal, an editor). Folders only, never files or links: a file handed to
  Terminal would be run. A tool spawned by the plugin cannot do this itself
  (`lsopen` is denied in the sandbox), so the host does it after the check.
- `ocelot.storage` (tier A, no permission: it is the plugin's
  own data) — `get(key)`, `set(key, value)`, `remove(key)`, `keys()`; strings
  only (`JSON.stringify` what is structured), kept in
  `$OCELOT_PLUGIN_DATA/storage.json`. Keys are 1–256 characters without
  control characters, a value at most 64 KB, at most 1 000 keys and 1 MB in
  all; a refused write throws and changes nothing. The file name is reserved:
  a tool the plugin spawns writing it is overwritten by the next `set`. A
  damaged file starts the store empty (logged) and is replaced on the next
  write. Tier B has the data folder itself and needs no API.
- `network.client` — outbound IP connections
  from the processes the plugin runs: its tier-B child, or the tools a script
  spawns. Without it the Seatbelt profile (§4.1) denies every socket,
  Unix-domain ones included (`ssh-agent`, container engines). It never allows listening
  sockets.

Inside an archive the context paths are not files on disk:
plugin commands do not apply there unless the command's availability lists
`"schemes": ["archive"]`, and plugin columns are not requested at all.

Permissions are displayed in Settings ▸ Plugins; enabling a plugin = consent
to exactly that permission set **and to its files as they are then**. The
host — never the plugin, which cannot be trusted about itself — hashes the
plugin folder (`PluginContentFingerprint`: SHA-256 over every file's path,
execute bit and contents, sorted; a link recorded by where it points, never
followed; hidden names, `.DS_Store` among them, left out the way Install
Plugin… leaves them out, the entry always in; the installer's limits of
1 000 files, 64 MB and 16 levels, past which the plugin is refused with the
reason). The hash runs off the main actor after every scan, again before
every runtime start and before every tier-B worker start, a relaunch after
a crash or a timeout included (`HostServices.confirmFiles`), never shared
with one started earlier; menus render from the manifest meanwhile. A manifest update that changes the permission
set, or files that changed since the user enabled the plugin, turn it off
until the user enables it again, and Settings ▸ Plugins says which. Install
Plugin… shows a replacement first, so an update through it that keeps the
permissions keeps the consent, for the new files.

Consents live in `OcelotFM/plugin-consents.json`, beside the Plugins
folder, where no plugin may write (their folders are `PluginData/<id>`
only) — never in UserDefaults, which a sandboxed child can reach through
the preferences service even when file writes are denied. Other programs
running as the user can write the file, so it is signed: an HMAC-SHA256
over the consents under a 32-byte random key that Ocelot keeps in the
login Keychain (`KeychainConsentKey`, not synchronized). The Keychain hands
the key to Ocelot without asking and to any other program only with the
user's permission. The key is read off the main actor before the first
scan, and only when a consent file exists; it is made, off the main actor
too, when the first plugin is turned on. Someone who never turns a plugin
on never has the Keychain asked. A damaged file, one without a valid signature (written by something
else, or before signing existed) or a missing key disables every plugin
until the user enables it again; it can never enable one. Without a key
(the Keychain refused) a plugin can still be turned on for the session,
but the consent is not kept.

**Contributions are known by their owner.** The host registers a command as
`plugin:<plugin id>/<command id>` and a column as `plugin:<plugin id>/<column
id>`; the cache keys carry the owner too. Two plugins may declare the same
command or column id (`status`, `refresh`), and every menu item, column and
cached value still reaches exactly the plugin that declared it — never "the
first plugin that matches". The plugin itself keeps seeing its own ids.
Every host-API entry point checks the manifest grant and throws a
`PermissionDenied` error into the plugin otherwise.

### 4.1 Confinement (Seatbelt) — tier-B children and spawned tools

A child process is an ordinary process, and macOS charges its file access to
the *responsible* process — Ocelot. Unconfined, it could read whatever Ocelot
may read (Full Disk Access included), use the network, write anywhere and
reach system services in Ocelot's name, whatever its manifest says. So
nothing a plugin causes runs directly: `ProcessPluginRuntime` runs a tier-B
entry, and `SandboxedTool` every `ocelot.spawn` tool, as
`/usr/bin/sandbox-exec -p <profile> -D … -- <executable>` with the profile
from `PluginSeatbelt` (2026-10-18, second pass the same day):

| | Allowed | Denied |
|---|---|---|
| Write | `$OCELOT_PLUGIN_DATA` = `OcelotFM/PluginData/<id>/` (persistent) and `$TMPDIR` = a per-plugin folder under the user's temporary folder; `/dev/null` | everything else — the plugin's own code folder (it is the cwd), `/tmp` and the user's temporary folder *around* `$TMPDIR` (Ocelot's own files in flight live there: extracted archives). Tools that save through that folder whatever `$TMPDIR` says — ImageIO's `sips` — fail; convert images in a tier-B plugin of your own instead. `perl` cannot start at all under the profile (its startup needs a sysctl write); use `python3` or a shell |
| Read | everything not listed on the right | **other plugins' folders** — the `PluginData` and temporary roots are closed and only the plugin's own two are open again (a token one plugin caches is not readable by the next); `~/.ssh`, `~/.gnupg`, `~/.aws`, `~/.docker`, `~/.kube`, `~/.netrc`, gcloud config, `~/Library/` Keychains, Cookies, Mail, Messages, Safari, the Mail and Safari containers, the profiles of the common browsers (reads *and* writes) |
| Network | outbound IP with `network.client` | all sockets without it; listening always |
| Services | | the preferences service (`user-preference-write`: a file rule does not stop cfprefsd — and that is where consents used to live), the pasteboard, `SecurityServer` / `securityd` (keychain items and credential prompts in Ocelot's name), Apple Events (`appleevent-send` and its service), launchd (`com.apple.xpc.launchd*`, so nothing outlives the sandbox), the privacy daemon (`tccd`: a plugin uses the folder access Ocelot already has — Desktop, Documents, Downloads — but can never raise a privacy prompt in Ocelot's name; a folder Ocelot was not granted is refused, not asked for), registering a Mach service, Launch Services opens (`lsopen`), `sysctl` writes, NVRAM |
| Processes | signals to itself and its own children | signals to any other process (`kill` of another app) |

Rules are denied by *service name*, never by executable path: a plugin can
copy `/usr/bin/defaults` into its data folder and run the copy, and the copy
hits the same wall. Each row was checked on a live process and is covered by
PluginSeatbeltTests against the unconfined control; the rows that need the
app's own privacy grants or would open another app (TCC, Apple Events,
Launch Services) are checked by the self-test below.

### 4.2 Sandbox self-test (debug builds)

`SandboxSelfTest` (PluginHost) runs every rule above as a shell snippet
under the real launcher and the real profile — the way a plugin's tool
would run — and reports PASS / FAIL per rule, INFO for known limits and
experiments, SKIP for what cannot run here. Debug builds offer it in
Settings ▸ Plugins ▸ Sandbox Self-Test… and at launch:

```
open "Ocelot File Manager.app" --args -OcelotSandboxSelfTest /path/to/report.txt
```

The unit tests run the headless probes (`SandboxSelfTestTests`); the
interactive ones (privacy-protected folders, Apple Events, Launch Services)
run only in the app, with the app's own grants. A red line is a rule that
did not hold on this machine; the detail says what ran and what the system
answered. Every probe cleans up whatever a failed rule let through. New
rules go into `SandboxSelfTest.probes` next to their profile line, so the
self-test and the profile cannot drift apart.

- **Paths never become profile text.** The profile is a constant; the three
  folders reach it as `-D DATA_DIR=…` / `TEMP_DIR` / `HOME_DIR` parameters, so
  a quote or parenthesis in a folder name cannot alter the policy. `<id>` is
  percent-encoded into one path component (a leading dot too, so `..` cannot
  climb), and a folder that resolves outside its root (a planted symlink) is
  refused. Seatbelt matches resolved paths, so every folder is `realpath`ed.
- **Reads stay broad on purpose.** The process is long-lived and is asked about
  selections the user makes later, so the profile cannot list them up front.
  The private areas above are the denylist; everything else Ocelot can read,
  the plugin can read. Closing this needs per-call access (the paths in each
  request), which Seatbelt cannot grant to a running process: it would take the
  XPC/ExtensionKit transport (planned) with security-scoped
  bookmarks. Likewise, a well-behaved tool honours `$TMPDIR`; one that hard-codes
  `/tmp` (`/bin/sh` here-documents do) fails to write there.
- **Spawned tools get a fresh seatbelt per call** (the plugin's data and
  temporary folders, the network only with `network.client`), and their
  children inherit it: `sh -c`, `find -exec`, `git -c core.sshCommand=…` run
  inside. The tool is started with `posix_spawn` as the leader of its own
  process group, with only stdin/stdout/stderr inherited (none of Ocelot's
  open files or sockets); output is read in 64 KB slices and capped at 1 MB
  per stream, and past the cap or the 8 s limit the whole group is stopped
  (`SIGTERM`, then `SIGKILL`) — a `sleep` left behind by `sh -c` goes too.
- **`sandbox-exec` is deprecated** (since macOS 10.8) but still ships and works,
  and Apple's own tooling uses the same profiles. If it disappears, everything
  **fails closed**: a tier-B launch refuses with "process plugins never run
  unconfined" (a strike), a spawn returns `error: … tools never run unconfined`. The replacement is a
  small bundled launcher with the App Sandbox entitlement (a sandbox survives
  `exec`, so the plugin inherits it), or the XPC/ExtensionKit migration above;
  both touch entitlements and are the maintainer's decision.
- The App Store edition is sandboxed itself and has no tier B, so none of this
  applies there.

## 5. Extension points (v1)

commands (context menu "Extensions" section + "Plugins" menu; **no keyboard
shortcuts for plugins in v1** — avoids conflicts), list-view columns, icon
badges.

**Command placements** (`placement` in the manifest):

| placement | where it renders | `CommandContext` it receives |
|---|---|---|
| `contextMenu` | right-click on files / empty area, Extensions section | `surface: "selection"`, `selectionPaths` = the selection |
| `pluginsMenu` | the Plugins menu | same as above (current pane) |
| `menuBar` | built-ins only (View, Go, …); a manifest asking for it is treated as `pluginsMenu` | — |
| `tabMenu` | right-click on a tab, Extensions section | `surface: "tab"`, `selectionPaths: []`, `directoryPath` = the tab's folder |

Every surface is rendered from the same CommandRegistry the built-ins use
(the tab menu's Duplicate / Close Others… are descriptors with placement
`tabMenu`), so a plugin command appears next to them with one manifest line.
Availability rules are evaluated per surface: for `tabMenu` the selection is
always empty, so such commands need `"minSelection": 0`. Explicitly *not* in v1: arbitrary views, event subscriptions with veto
power, VFS providers (the seam exists; shipping it is Appendix work).

### 5.1 Planned after v1: locations (sidebar roots) for VFS providers

A question that comes up: can a plugin add its own root node to the sidebar
tree, e.g. a WebDAV or SFTP server? Not in v1, by design — but the seams are
there: `ProviderRegistry` resolves providers by URL *scheme*, so a tier-B plugin
that implements `FileSystemProvider` over RPC (say `webdav://` or `sftp://`)
makes every pane, breadcrumb and tree node work unchanged for its scheme. The
missing piece is a manifest contribution:

```json
"locations": [ { "id": "dav.work", "title": "Work WebDAV", "scheme": "webdav",
                 "root": "webdav://files.example.com/", "symbol": "externaldrive.badge.wifi" } ]
```

The host renders each location as a tree root under a "Plugins" sidebar section,
builds `TreeNode`s through the provider for that scheme (listing streamed over RPC,
watcher-as-capability optional), and never blocks the UI: unreachable roots show
a badge and expand lazily. Note that macOS already mounts WebDAV/SMB/AFP/NFS/FTP
natively through Connect to Server (⌘K, NetFS), which then appears as an ordinary
volume — plugin providers are for protocols the OS does not mount (cloud APIs)
or for richer behavior than a mount can offer. Archives as folders are built in;
WebDAV and S3 clients are built-in providers in every edition, and SFTP and FTP
are planned.

## 6. Columns & caching contract

Column values are pulled **batched**: one `values(paths[], columnID)` call per
visible directory load (cap 2 000 paths, beyond that the column shows "…").
Host caches by `path | mtime | columnID`; the pane's DirectoryWatcher event
drops that directory's cache entries. A column call has a 2 s budget; timeout
→ empty cells + strike (§7). Providers must be pure lookups — no mutation.
The host reads the returned object one level deep and only for the paths it
asked about: `{path: string | number | {symbol, color} | null}`. Keys it did
not ask for and anything nested below a value are ignored, never copied.
**Nothing visible comes out of a column call**: `ocelot.notify`,
`ocelot.openURL` and `ocelot.openInApp` throw from a column provider, and a
tier-B `notify` outside an `execute` is dropped with a log line — columns run
on every directory load, without the user asking.

**Invalidation.** The cache key is the path, its mtime and the
column, so a value that depends on something else (`git status` after
`git add`, an index rebuilt) stays stale until the folder changes. A plugin
that knows better says so: `ocelot.invalidateColumn("c", paths?)` (tier A) or
the notification `invalidateColumn {column, paths?}` (tier B) drops exactly
that plugin's entries for those paths — every path when omitted — and the
panes re-ask for the rows on screen. Only the plugin's own declared columns
(another plugin's values are unreachable by construction of the key); never
from a column call, which would loop; at most 10 a second per plugin, the
rest is dropped with a log line; at most 2 000 paths per call.

**Refresh triggers.** A column may name files whose change
makes its values stale: `"refreshWhenChanged": [".git/index"]`. Each entry is
a relative path (no `..`, no leading `/` or `~`, ≤ 256 characters, at most 4
per column) looked up in the shown folder and then each ancestor (≤ 32), the
way git finds its repository. The host watches the found file's folder (a
file replaced by renaming a new one over it — git's `index.lock` — is still
seen), debounces a burst into one change, drops the column's cached values
and the panes re-ask. The plugin is not called for it and learns nothing:
the watch is the host's. Network volumes are never looked up or watched; at
most 16 watched folders in all (least recently used out); disabling or
reloading the plugin stops its watches. An invalid entry makes the manifest
incompatible.

**Typed columns and visibility.** A column may
declare `"type"`: `"text"` (default — strings, numbers shown as
text, badges), `"number"` (numbers, right-aligned, sorted numerically),
`"size"` (a number of bytes ≥ 0, formatted like the Size column), `"date"`
(an ISO-8601 string such as `"2026-10-15T12:00:00Z"` or `"2026-10-15"`,
shown in the user's date format, sorted by time) or `"badge"` (`{symbol,
color}` only). The host never trusts the declared type: a value of another
type becomes an empty cell and a line in the plugin's log. An unknown type
fails the manifest.
`"defaultVisible": false` keeps a column hidden until the user turns it on
from the list header's context menu (every column except Name is listed
there, plugin columns under the plugin's name). **A hidden column is never
asked for values** — it costs the plugin nothing.

```json
"columns": [ { "id": "photos.taken", "title": "Taken", "type": "date", "defaultVisible": false } ]
```

## 7. Watchdog & failure policy

Per plugin: 3 strikes (timeout, thrown exception at top level, malformed
response, tier-B crash) → auto-disable with a toast and a "Re-enable" in
Settings. The auto-disable withdraws the consent (§4): a rescan or the next
launch does not hand out three fresh strikes; only the user re-enables. Tier B
hang → SIGTERM to the worker's whole process group, SIGKILL one second later
for whatever ignored it, then strike. Tier A hang cannot be killed mid-call
(JavaScriptCore has no safe preemption): the call's continuation is
abandoned, the plugin is marked unresponsive, no further dispatch until
reload. All plugin calls are async with explicit timeouts; the UI thread never
waits on a plugin. Tier A serves one call at a time, so the host queues its
calls (commands and column requests alike) and a call's timeout starts when
the call runs, not while it waits behind another one: a slow but healthy
script used twice in a row is not taken for hung, and a call queued behind
a hung one is dropped without a second strike. Tier B gets its requests
as they come.

**Output limits.** `notify`: title and body cut at 4 096
characters, at most 10 a minute per plugin. The window shows a notice
after a label of its own, "Plugin “<manifest name>”" in bold, with the
plugins symbol: the runtime fills the name from the manifest it loaded,
never from the call, so a title that names the app still reads as the
plugin's (`PluginNotice`). A notice has a level:
`"warning"`, or information for anything else, a missing level
included. The window keeps one queue per level, shows warnings above
information and the count when more than one waits; Dismiss brings up the
next. `log` and stderr lines: cut at
4 096 characters, at most 100 a second; past that the rest is dropped and the
next line that gets through says how many were. A command may open one link
or app (`openURL` / `openInApp`); a second call throws. `spawn` takes at most
256 string arguments. Plugin, command and column ids are letters, digits,
`.`, `_` and `-` (up to 128, not starting with `.`): a manifest with anything
else is incompatible — ids are joined into qualified ids and folder names.

**Manifest and value limits.** A manifest is incompatible
when its name, a command title or a column title is longer than 128
characters, its version longer than 64, it declares more than 64 commands,
more than 16 columns or the same command or column id twice, a column width
outside 20…1000, or an availability rule with more than 32 schemes or types
(each at most 255 characters). The entry is a regular file in the plugin's
folder, not a link; a script entry is at most 4 MB. A column cell's text is
cut at 1 024 characters and a badge's symbol and colour names are at most 64,
for both tiers. A log level is `debug`, `info`, `warning` or `error`;
anything else is logged as `info`. The script's top level runs lazily, often
during a column request, with no folder: it registers handlers, and
`notify`, `openURL`, `openInApp`, `invalidateColumn` and `spawn` throw there.
A tier-B message nested deeper than 32 levels is malformed. A tier-B worker
that fails its `initialize` handshake is stopped (a strike), as is one that
exits on its own.

## 8. Threading rules (tier A)

One `JSContext` per plugin, confined to one serial `DispatchQueue`. All
host→JS calls hop to that queue; results come back as plain Codable data
(never `JSValue` outside the queue). `context.exceptionHandler` logs and
strikes. Host objects are exposed via `JSExport` protocols; blocks captured by
the context must not retain the runtime strongly (weak host, or you leak the
context on reload).

## 9. Versioning

Host API is semver'd independently of the app. The current version is
`0.9`, the API the first release ships with; below `1.0` it may still
change incompatibly before it settles. A manifest written for it declares
`"hostAPI": { "min": "0.9", "max": "1" }`: this version and every 1.x.
Additions bump minor; breaking changes bump major and keep the previous major
callable for one release cycle. The JS surface and the tier-B message schema
are generated from the same Swift Codable types (`Engine/Extension`), so the
two transports cannot drift.

## 10. Developer experience

Settings ▸ Plugins: Install Plugin…, Reveal Folder, Reload All, per-plugin log tail. Dev mode
watches the Plugins folder (reusing `DirectoryWatcher`) and hot-reloads
changed plugins. `PluginSDK/` in the repo holds the annotated demo plugins
from Phases 15–17 as templates.
