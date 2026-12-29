<div align="center">

# Ocelot File Manager

**A file manager for the Mac with a folder tree, real Cut and Paste, and tabs.**

[![Version](https://img.shields.io/github/v/tag/ocelot-app/ocelot-file-manager?label=beta)](https://getocelot.app/#downloads)
![macOS 14.4+](https://img.shields.io/badge/macOS-14.4%2B-000000)
[![Notarized](https://img.shields.io/badge/notarized-yes-34c759)](https://getocelot.app/#downloads)
[![License: GPLv3](https://img.shields.io/badge/license-GPLv3-blue)](LICENSE)

[**Download**](https://getocelot.app/#downloads) ·
[User guide](docs/user/README.md) ·
[Shortcuts](#keyboard-shortcuts) ·
[Build from source](#building)

</div>

A file manager for macOS with a folder tree in the sidebar, tabs, Cut and
Paste for files, folder sizes right in the list, advanced search, archives
that open as folders, built-in WebDAV and S3 clients, and plugins that add
features of their own. Written in Swift (SwiftUI and AppKit), Apple
frameworks only. macOS 14.4 or later.

The name is a backronym: **O**celot **C**an **E**xplore **L**ocal &
**O**nline **T**rees.

Status: public beta. Download the signed and notarized disk image from
[getocelot.app](https://getocelot.app/#downloads), or build it yourself
(below).

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/navigate-move-dark.webp">
  <img src="docs/assets/navigate-move-light.webp" width="880" alt="Folders expand in the sidebar tree and ⌘T opens a tab; files are cut with ⌘X, pasted into another folder with ⌘V and moved back with ⌘Z; a pasted file whose name is taken is shown next to the existing one, and Keep Both names the copy 'Opening poster 2.pdf'">
</picture>

## What it does

### Browsing

- **One tree** in the sidebar: Favorites, Home, disks, cloud folders,
  AirDrop, Network, Tags and the Bin.
- **Favorites** are your bookmarks: drop any folder on them, remove any
  you don't need, or import the ones you have in Finder.
- **Tabs** you can drag, and a path bar you can click or type into.
- **Each folder keeps its own view**: a list, icons or a gallery, with its
  own sorting and columns.
- **Folder sizes** right in the list: every folder on screen is measured
  automatically in the background, so you see what takes up the space and
  can sort by it. Sizes are kept between launches and measured again when
  something inside changes.
- **Your tabs come back** at launch, and a missing disk or server never
  holds the window up.

### Files

- **Cut, Copy and Paste**, or drag between folders, the sidebar and other
  apps.
- **Rename** with F2, or several files at once with Batch Rename.
- **Progress and Cancel** for every operation, and **Undo** for all but
  Delete Permanently and deletes, uploads and copies on a server.
- **New Document**: text, Markdown, rich text, .docx, .xlsx, .pptx or your
  own templates.
- **Properties**: sizes, dates, flags and permissions.

### Search

- **By name**, with wildcards or regular expressions, or **by contents**
  through Spotlight.
- **Filters** by kind, date, size and tag; results appear as they are
  found.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/search-dark.webp">
  <img src="docs/assets/search-light.webp" width="880" alt="⌘F searches by name, a filter narrows the results to documents, and a search that includes archives lists the matches grouped by folder">
</picture>

### Archives

- **zip, 7z, rar, tar, iso** and more open like folders: browse them,
  preview, search inside, copy files out.
- **Edit a file** inside a zip or tar archive: open it, save it, and Ocelot
  offers to update the archive.
- **Extract** with progress and Undo; password-protected zips work.
- **Compress** makes zip archives.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/views-archives-dark.webp">
  <img src="docs/assets/views-archives-light.webp" width="880" alt="A folder is shown as a list with folder sizes, as icons with Properties open, and as a photo gallery; then a zip archive opens like a folder and files copied out of it are pasted into Downloads">
</picture>

### Network

- **Computers on your local network** and their shares in the sidebar.
- **Connect to Server** (⌘K) for SMB, AFP, NFS, FTP and WebDAV shares.
- **Built-in WebDAV and S3 clients**, with passwords in the Keychain.
- **Share Screen** and **AirDrop** right in the sidebar.
- **A slow server** never freezes the window.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/network-dark.webp">
  <img src="docs/assets/network-light.webp" width="880" alt="Computers on the local network and saved servers appear in the sidebar; signing in to another Mac shows its shared folders, Share Screen asks it to show its screen, and AirDrop takes the files dropped on it">
</picture>

### Other apps

- **"Open in Ocelot"** in the Services menu, and an `ocelot` command for
  Terminal.
- **"Show in Finder"** in other apps opens Ocelot, if you want it.
- **AppleScript** with Finder's terms, and **Shortcuts** actions.
- **An MCP server**: an AI assistant can see the selection and open
  folders. It reads names, never file contents, and cannot permanently
  delete files. Off by default.

### Plugins

- **In JavaScript or as a separate program**, they add commands, list
  columns and icon badges.
- **Permissions are off by default** and shown before you enable a plugin.
- **Sandboxed**: a plugin writes only to its own folders and goes online
  only with your permission. It can read your files, but not passwords,
  mail, messages or the profiles of the common browsers.

### Languages

- **34 languages**, following the language of macOS: Arabic, Catalan,
  Chinese (Simplified and Traditional), Croatian, Czech, Danish, Dutch,
  English, Finnish, French, German, Greek, Hebrew, Hindi, Hungarian,
  Indonesian, Italian, Japanese, Korean, Malay, Norwegian, Polish,
  Portuguese, Romanian, Russian, Slovak, Spanish (Spain and Latin America),
  Swedish, Thai, Turkish, Ukrainian and Vietnamese.

## Known limitations

- **It is a beta.** Keep a current backup of anything you cannot afford to
  lose.
- **Some steps cannot be undone**: Delete Permanently, a deletion on a disk
  without a Trash, and deletes, uploads and copies on a server.
- **In an archive** you can only change a file that is already there, and
  only in zip and tar; Compress makes only zip.
- **A copy cannot be paused** yet, only cancelled.
- **Search by contents** works only on volumes Spotlight indexes.
- **Folder sizes** are measured on local disks only, and need Full Disk
  Access.
- **macOS asks once** for access to Desktop, Documents and Downloads the
  first time Ocelot opens them.

## Keyboard shortcuts

| You want to… | Press |
|---|---|
| Open the selected item | <kbd>Return</kbd> |
| Rename | <kbd>F2</kbd> |
| Move files | <kbd>⌘</kbd> <kbd>X</kbd>, then <kbd>⌘</kbd> <kbd>V</kbd> |
| Take the last step back | <kbd>⌘</kbd> <kbd>Z</kbd> |
| Go back | <kbd>⌫</kbd> with nothing selected, or <kbd>⌘</kbd> <kbd>[</kbd> |
| Go up a level | <kbd>⌘</kbd> <kbd>↑</kbd> |
| Type a path | <kbd>⌘</kbd> <kbd>L</kbd> |
| Open a new tab | <kbd>⌘</kbd> <kbd>T</kbd> |
| Show hidden files | <kbd>⌃</kbd> <kbd>⌘</kbd> <kbd>H</kbd> |
| Connect to a server | <kbd>⌘</kbd> <kbd>K</kbd> |

Every shortcut: [docs/user/shortcuts.md](docs/user/shortcuts.md).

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

The app comes without warranty (see [License](#license)); what cannot be
undone is listed under [Known limitations](#known-limitations).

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
