# Changelog

User-visible changes, newest first.

## 0.3.2 — 2027-01-02

- A disk connected while Ocelot is open appears in the sidebar.
- Changes in a folder show up sooner, also while many files change.
- Big RAR and 7z archives open much faster.
- Extracting an archive keeps files stored with full paths, and Ocelot
  names the links and other items it leaves out.
- Archives larger than 4 GB made with Compress open in other programs.
- Changes saved after "Don't Update" are kept, and Ocelot asks about them
  later.
- Files on servers: Ocelot takes more care not to replace someone else's
  changes, and reports a download that is not complete.
- Merging folders with Replace keeps both files when two of them differ
  only in upper and lower case.
- A new window opens your last folders when no other window is open.
- Clearer messages when a file or folder cannot be opened, copied or
  deleted.
- The default file manager setting explains what macOS allows.
- A blue frame no longer stays around the files after a drag.

## 0.3.1 — 2026-12-28

- After an update Ocelot says which version you now have.
- Messages above the tabs close with a cross.

## 0.3.0 — 2026-12-28

- Files in zip and tar archives can now be edited and saved back into the
  archive. Ocelot watches opened files for changes.
- Folders in the sidebar have the same context menu as files: Rename,
  Paste, Tags, Properties and more.
- Items in archives and on servers can be dragged to other apps, and items
  in archives also to the sidebar and the path bar. Dragging works from
  the gallery too.
- Fixed the pointer shown while dragging files, and copying by dragging
  with ⌥ held.
- Replace keeps the old item until the new one has arrived whole, and says
  that the old one goes to the Trash.
- Delete Permanently checks the whole selection first: if an item cannot
  be deleted, nothing on a local disk is.
- Ocelot asks before it quits while a file operation is running.
- Rename and Delete are in the menus for items on WebDAV and S3 servers.
  When a server makes only a part of a change, Ocelot says so.
- Shortcuts in dialogs no longer act on the files behind them, and the
  keyboard works right after a change of the view.
- Without Full Disk Access folder sizes are off, so macOS no longer asks
  about each protected folder.
- An update for which macOS asks for an administrator's password now
  installs. If Ocelot asks for the password when it updates to 0.3.0,
  download this version from the site and replace the app by hand, once.
- Fixes that make archives, plugins, servers and updates safer to use.

## 0.2.2 — 2026-12-22

- A network folder that stops answering no longer freezes the window, and
  Cancel during a copy from or to it works at once.
- A copy installed by another account can now update itself: macOS asks
  for an administrator's name and password. This works from the next
  update on.
- Small interface fixes.

## 0.2.1 — 2026-12-19

- The context menu starts with what you use most: Open in New Tab, Open
  and Quick Look. Compress, Extract and Make Alias have a group of their
  own. Hold ⌥ for Open in New Window.
- Switching tabs is quicker.
- The Properties panel no longer spills over the file list when it is
  narrow or in languages with longer words.
- Smaller changes: Go ▸ Enclosing Folder is now called Up, and Russian
  and Swedish name the Applications and Downloads folders as macOS does.

## 0.2.0 — 2026-12-18

- Ocelot updates itself. Once a day, and from Ocelot ▸ Check for
  Updates…, it asks getocelot.app for the newest version, shows what
  changed and installs it with Install and Relaunch, only if it is signed
  by the developer and notarized by Apple. Settings ▸ General turns the
  daily check off. Version 0.1.0 has no updater: install this version
  over it by hand once.
- 34 languages, twenty-three of them new. In Arabic and Hebrew the
  window reads from right to left, as the system's own apps do.
- Better protection for system folders, your home folder and the
  folders macOS keeps in it: they can no longer be renamed, moved or
  deleted.
- Moving items to another disk no longer risks losing them: an original
  is deleted only after its copy is there and has the same size.
- A file opened from a WebDAV or S3 server in another app no longer
  loses what you save. Changes wait in Window ▸ Changes to Upload, and
  before uploading Ocelot checks that nobody else changed the file on the
  server.
- Archives are extracted straight into their folder, without a question
  for big ones, and stop before the disk is full.
- Batch Rename no longer freezes on a slow regular expression.
- Fixes that make archives, plugins and servers safer to use.
- Smaller changes to menus and dialogs: Move to Trash instead of Delete,
  Return answers Cancel before anything that cannot be undone, shorter
  labels in several languages, Legal Notices in Settings.

## 0.1.0 — 2026-12-14

Published as 0.9.0; the versions were renumbered to start from 0.1.

- The first public release of Ocelot File Manager, a beta. Changes are
  listed here from this release on.
- Report problems and ideas in the repository's Issues; a vulnerability
  goes the private way described in SECURITY.md.
