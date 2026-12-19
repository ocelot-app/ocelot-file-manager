# Ocelot File Manager

A file manager for macOS with a folder tree in the sidebar, tabs, Cut and
Paste for files, one Undo step for every operation, conflict dialogs that
ask once per clash, archives that open as folders, built-in WebDAV and S3
clients, and plugins that show their permissions before you enable them.
Written in Swift (SwiftUI and AppKit), Apple frameworks only. macOS 14.4 or
later.

The app shows as "Ocelot File Manager" in the Applications folder and
"Ocelot" in the menu bar; its executable, process and data folder are named
`OcelotFM`.

The name is a backronym: **O**celot **C**an **E**xplore **L**ocal &
**O**nline **T**rees.

Status: public beta. Download the signed and notarized disk image from
[getocelot.app](https://getocelot.app/#downloads), or build it yourself
(below).

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/navigate-move-dark.gif">
  <img src="docs/assets/navigate-move-light.gif" width="880" alt="Folders expand in the sidebar tree and ⌘T opens a tab; files are cut with ⌘X, pasted into another folder with ⌘V and moved back with ⌘Z; a pasted file whose name is taken is shown next to the existing one, and Keep Both names the copy 'Opening poster 2.pdf'">
</picture>

## What it does

**Browsing.** One sidebar tree: Favorites (your bookmarks), Home, the
startup disk, cloud folders, external disks, Recents, Shared, AirDrop,
Network, Tags and the Bin. Tabs with drag reorder; a
path bar you can click or type into; Back, Forward and Up. Each folder
remembers its own view: list, icons in three sizes or a gallery, with its
sorting and columns. Folder sizes are measured in the background and kept
across launches. Links and aliases behave predictably: a link to a folder
opens at the link's path, a broken link offers to be repaired. The session
is restored at launch and never waits for an unreachable folder.

**Files.** Cut, Copy and Paste, drag and drop between panes, tabs, the
sidebar and other apps. Name clashes are asked about one at a time (Skip,
Replace, Keep Both; Merge for folders), with "Do the same for the rest".
Every operation shows progress, can be cancelled, and is one Undo step,
apart from what cannot come back: Delete Permanently, and deletes, uploads
and copies on a server. Rename in place, New Folder, New Document (text, Markdown, rich text,
blank .docx, .xlsx and .pptx files, your own templates), Duplicate, the
Trash, Delete Permanently, Lock, tags, custom folder icons, Compress,
Open With and the system-wide default app for a type. Properties show
size, dates, flags and Sharing & Permissions, applied after a confirmation
as one Undo step.

**Search.** By name (plain text with wildcards, or regular expressions)
and by contents through Spotlight, with kind, date, size and tag filters;
results stream in, grouped by folder or by match, and open in their
folders.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/search-dark.gif">
  <img src="docs/assets/search-light.gif" width="880" alt="⌘F searches by name, a filter narrows the results to documents, and a search that includes archives lists the matches grouped by folder">
</picture>

**Archives.** zip, jar, tar (gz, bz2, xz), 7z, rar, cpio, xar and iso open
as read-only folders: browse, Quick Look, copy out, drag out, search
inside; Extract to Here and Extract All… with progress and Undo;
password-protected zips. Compress makes zip archives.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/views-archives-dark.gif">
  <img src="docs/assets/views-archives-light.gif" width="880" alt="A folder is shown as a list with folder sizes, as icons with Properties open, and as a photo gallery; then a zip archive opens like a folder and files copied out of it are pasted into Downloads">
</picture>

**Network.** Nearby computers and their shares in the sidebar; Connect to
Server (⌘K) mounts SMB, AFP, NFS and WebDAV shares. Slow or vanished
servers never freeze the window. Built-in WebDAV and S3 clients keep saved
servers in the sidebar and passwords in the Keychain.
Share Screen opens the system's Screen Sharing for a Mac in the list.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/network-dark.gif">
  <img src="docs/assets/network-light.gif" width="880" alt="Nearby computers and saved servers appear in the sidebar; signing in to another Mac shows its shared folders, Share Screen asks it to show its screen, and AirDrop takes the files dropped on it">
</picture>

**Other apps.** "Open in Ocelot" and "Reveal in Ocelot" in the Services
menu, an `ocelot` command for Terminal, and an optional role as the
default file manager. AppleScript with Finder's terms, so Finder scripts
run after the name swap; Shortcuts actions; and an MCP server, so an AI
assistant can see the selection and open folders (it reads names, never
file contents, and changes nothing).

**Plugins.** JavaScript plugins (one isolated context each) and
external-process plugins (JSON-RPC over stdin and stdout) add commands to
the context menus and the Plugins menu, columns to the list and badges to
icons. API permissions are deny-by-default and shown before you enable a
plugin. Every process a plugin causes runs in a sandbox: it writes only to
the plugin's own folders and reaches the network only with permission, but
it can read what the app can, apart from credentials, mail, messages,
browser data and other plugins' folders.

## Documentation

- [User guide](docs/user/README.md): getting started, browsing, files,
  permissions, search, archives, network, automation, troubleshooting, and
  the [keyboard shortcuts](docs/user/shortcuts.md), generated from the
  app's own menu table.
- [Plugin guide](docs/plugins/README.md): a first plugin in ten minutes,
  the manifest, permissions, the JavaScript and process runtimes, columns,
  debugging, publishing. The design behind it is [PLUGINS.md](PLUGINS.md);
  three demo plugins are in [PluginSDK](PluginSDK/README.md).
- [CONTRIBUTING.md](CONTRIBUTING.md), [ARCHITECTURE.md](ARCHITECTURE.md),
  [SECURITY.md](SECURITY.md).

## Support

Each major version receives security fixes for at least two years after
its release, free of charge, whether you bought it or built it from
source ([SECURITY.md](SECURITY.md)).

Keep a current backup of anything you cannot afford to lose. Most
operations can be undone, but Delete Permanently, emptying the Trash and
changes on a server cannot, and the app comes without warranty (see
[License](#license)).

## Building

Requires a Mac with Apple silicon, Xcode 27 and
[XcodeGen](https://github.com/yonaskolb/XcodeGen). The Xcode project is
generated from `project.yml` and not checked in.

```bash
make gen      # generate Ocelot.xcodeproj
make build    # Debug build into ./DerivedData.noindex
make test     # unit tests, no GUI
make run      # rebuild and relaunch the app
make check    # lint + gen + build + test
make build CONFIG=Release   # hardened runtime, as distributed
```

Debug builds are signed ad hoc and not sandboxed; macOS asks once for
access to Desktop, Documents and Downloads. [CONTRIBUTING.md](CONTRIBUTING.md)
has the rest: the other targets, the style, the tests, what a pull request
needs.

## License

Open core. The core — this repository without `PluginSDK/` — is licensed
under the GNU GPLv3 with the [Ocelot Plugin Exception](PLUGIN_EXCEPTION.md):
a plugin that talks to the app only through the documented plugin API may
use any license. The full text is in [LICENSE](LICENSE), with the
copyright notice and the additional terms at its end. `PluginSDK/` is under
the [MIT License](PluginSDK/LICENSE), so plugin authors copy the demos
freely. Contributions are accepted under the [Contributor License
Agreement](CLA.md), which lets the same code ship in every build. The Pro
module is proprietary and lives in its own repository. The names "Ocelot"
and "Ocelot File Manager" and the app icon are not covered by these
licenses; [TRADEMARKS.md](TRADEMARKS.md) explains what that means for
forks and your own builds. Third-party art in the app is listed in
[ACKNOWLEDGEMENTS.md](ACKNOWLEDGEMENTS.md).
