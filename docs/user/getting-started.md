# Getting started

## Install

Ocelot File Manager runs on macOS 14.4 or later. Download the disk image
from [getocelot.app](https://getocelot.app/#downloads), open it and drag
Ocelot File Manager into Applications. From there it keeps itself up to
date ([Staying up to date](#staying-up-to-date)).

You can also build it from source as
[CONTRIBUTING.md](../../CONTRIBUTING.md) describes; `make run` opens the
app.

The app is called "Ocelot File Manager" in the Applications folder and
"Ocelot" in the menu bar. Its process and its data folder are named
`OcelotFM`.

## First launch

The first launch asks whether Ocelot may open all your folders, which
macOS calls Full Disk Access. With it, macOS stops asking about each
protected folder and the list shows folder sizes. "Allow in System
Settings…" opens the right pane, with a small guide beside it that shows
where the switch is: turn Ocelot File Manager on and choose Quit & Reopen
when macOS offers it. If Ocelot is not in the list, drag the icon from the
guide into it. "Not Now" closes the window until the next launch; "Don't
show this again" keeps it away, and Help ▸ Welcome to Ocelot shows it again.
Once the access is granted, it no longer opens by itself.

Without Full Disk Access the app works as well. The first time it reads
your Desktop, Documents or Downloads folder, macOS asks whether to allow
it. Allow it, or the folder shows a "No permission" message; the answer can
be changed later in System Settings ▸ Privacy & Security ▸ Files and
Folders. Folder sizes stay off, because measuring them would reach every
protected folder and raise those questions one after another; the switch in
Settings ▸ General is grey until the access is granted.

The first window opens at your Home folder. From then on the app opens the
windows and tabs you had when you quit. If you close the last window and the
app continues to run, the next window opens with the tabs of the window you
closed. A new window (⌘N) beside an open one starts at Home. Settings ▸
General ▸ "Open at launch" has the other choices: "Home folder", or "Custom
folder" with a folder of your own. A saved folder that is unreachable, such as a share on a
computer that is off, does not hold up the launch: the window opens at Home
and a banner says which folder was skipped.

Such notices appear above the tabs and stay until you dismiss them.
Warnings are shown on top, other notices below. When several of one kind
are waiting, a number says how many, and Close (×) shows the next one.

## Staying up to date

Once a day Ocelot asks getocelot.app whether a newer version is out. When
one is, a window shows what changed in it; **Install and Relaunch**
downloads it, checks it and reopens the app in the new version, **Later**
leaves everything as it is. Ocelot ▸ Check for Updates… asks at once.
Settings ▸ General ▸ **Check for updates automatically** turns the daily
check off. The request carries the versions of Ocelot and of macOS and the
Team ID of the developer who signed this copy (the same in every copy from
getocelot.app), and nothing about you.

Before anything is replaced, Ocelot checks that the update information was
signed by the developer, that the download is exactly the file that
information describes, and that the new app is signed by the same developer
and notarized by Apple. If any check fails, nothing is installed and the
window says why. While files are being copied or moved, the installation
waits for them.

If another account of this Mac put the app into Applications, or your
account may not change that folder, macOS asks for an administrator's name
and password before the app is replaced. The window says so beforehand.
Ocelot never sees the password; if you cancel, the installed version stays.
After the password the new app is checked once more, in a folder that the
programs of your account cannot open.

A copy that cannot replace itself says so and offers the download page
instead: one opened straight from the downloaded disk image (move it to
Applications first), one on a disk that cannot be written, and one you built
from the source code.

Two early versions need a step by hand, once: download the newest version
from [getocelot.app](https://getocelot.app/#downloads) and replace the app in
Applications. Version 0.1.0 (published as 0.9.0) has no updater, and an
update of 0.2.2 that needs an administrator's password may not install.

## The window

- **Sidebar** on the left: one tree of places, from Favorites to the Bin.
  ⌃⌘S hides and shows it.
- **Tabs** above the file list. ⌘T opens one, ⌘W closes it.
- **Path bar** under the tabs. Click a folder in the path to go there, or
  press ⌘L to type a path.
- **File list** in the middle, as a list, as icons or as a gallery (⌘1 to ⌘5).
- **Status bar** at the bottom: how many items the folder holds and how many
  are selected; while an operation runs, its progress and a Cancel button.
- **Properties** (⌥⌘I) opens a panel on the right with the details of the
  selection: size, dates, flags, Sharing & Permissions, tags, Open With.
- **Toolbar**: New Folder, Cut, Copy, Paste, Move to Trash, the view modes, Sort
  and Properties by default. View ▸ Customize Toolbar… (or a right-click on
  the toolbar) changes the set; when the window is narrow, each group folds
  into one pull-down menu.

## Opening and selecting

A double-click, Return, ⌘O or ⌘↓ opens the selection: a folder opens in the
same tab, a file opens in its app, an application starts. Space shows the
selection in Quick Look; the arrow keys move through the files while it is
open.

A double-click never starts a rename. To rename, press F2, choose Rename in
the context menu, or click the name of an item that is already selected and
wait a moment.

A click selects an item, ⌘-click adds or removes one, ⇧-click selects a
range, ⌘A selects everything. In icon view and the gallery, a drag that
starts between items selects what the rectangle touches. Esc clears the
selection.

The context menu of an item has most of what the File and Edit menus have
for it.
It starts with the ways to open the item (Open in New Tab for a folder,
Open, Quick Look), then Compress and Make Alias. Hold ⌥ as you open the menu
and Open in New Tab becomes Open in New Window; hold ⇧ and Move to Trash
becomes Delete Permanently. The context menu of the empty area has New
Folder, New (documents), Paste, sorting and the view options. Plugins add
their commands to both, in the last group of the menu.

## Language

Ocelot follows the language of macOS. To run it in another language
than the rest of the Mac: System Settings ▸ General ▸ Language & Region ▸
Applications, add Ocelot File Manager and pick the language; it applies
the next time Ocelot opens.

## Settings

⌘, opens Settings. The tabs:

- **General**: what opens at launch; folders on top when sorting; hidden
  files; icon and text size; folder sizes in the background; the question
  before moving items to the Trash; archives in the sidebar tree; file
  icons (System, Mixed, By type); "Reset All Folders…" for the per-folder
  view settings; the configuration for an AI assistant
  ([Automation](automation.md#ai-assistants-mcp)).
- **Sidebar**: which places the sidebar shows and in which order (drag to
  reorder); the Favorites list; icon colours; the Recents period; the apps'
  folders in iCloud Drive; text tags beside colour tags.
- **Access & Startup**: Full Disk Access, the default file manager and the
  `ocelot` command line tool. See below and
  [Troubleshooting](troubleshooting.md).
- **Plugins**: the installed plugins, their permissions, their logs;
  double-click a `.ocelotplugin` file, or use Install Plugin… for a
  package, a folder or a zip; either way the app shows what the plugin asks
  for before installing it, turned off. See the [plugin guide](../plugins/README.md).
- **Legal Notices**: the third-party art in the app and its licence.

## Opening folders from other apps and from Terminal

**The Services menu.** Every app's context menu for a file or folder gains,
under Services, "Open in Ocelot" and "Reveal in Ocelot". The request lands
in the window used last; one request opens at most 20 folders as tabs and
says how many were left out.

**The `ocelot` command.** Settings ▸ Access & Startup ▸ Command line tool
installs a small shell script as `~/bin/ocelot` ("Install in ~/bin"), or
copies it to the clipboard ("Copy Script") for you to put wherever you
like. Make sure that folder is in your `PATH`.

```
ocelot               # the current folder
ocelot ~/Projects    # a folder opens in a tab
ocelot report.pdf    # a file is shown selected in its folder
```

**The default file manager.** Settings ▸ Access & Startup ▸ "Make Ocelot
the default file manager" makes the "Show in Finder" requests of other apps
open in Ocelot. Folders that other apps open come to Ocelot too, if macOS
allows it: macOS 26.7 keeps them for Finder, and Settings says so below the
switch. Finder also keeps the Desktop, its Dock icon and Dock folders, the
Open and Save dialogs and Spotlight's "Show in Finder". Turning the switch
off gives the role back.

AppleScript, Shortcuts and AI assistants: see [Automation](automation.md).

## Where the app keeps its data

| What | Where |
|---|---|
| Plugins, New Document templates, the database of per-folder views and saved servers | `~/Library/Application Support/OcelotFM/` |
| The cache of folder sizes (safe to delete) | `~/Library/Caches/<bundle id>/Cache.sqlite` |
| Settings, favorites, the saved session | the app's preferences |
| Passwords of saved servers and shares | the Keychain, as items named "Ocelot — <server>" |

Nothing of yours leaves your Mac. The app has no analytics; the one request
it sends to the internet by itself is the daily check for a new version,
which carries the versions of the app and of macOS and the Team ID of its
signature, the same in every copy (Settings ▸ General turns it off). Otherwise it connects to the servers and shares you open, and
looks for them on the local network while Network is open in the sidebar.
