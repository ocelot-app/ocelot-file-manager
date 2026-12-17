# Changelog

User-visible changes, newest first.

## Unreleased

- The update check now also says who signed the copy of Ocelot asking (a
  Team ID, the same in every copy from getocelot.app). A copy someone
  else built and signed is told getocelot.app has no updates for it, and
  stops checking until it is opened again.
- Your home folder and the folders macOS makes in it are now protected
  also when opened through System ▸ Volumes ▸ Data on the startup disk,
  where they appear a second time, and when the home folder's name is
  typed in another case.
- An S3 server that answers with a redirect now gets an error naming the
  address it pointed to: Ocelot sends nothing, an upload included, to
  another address.
- A plugin's notice now opens with "Plugin" and the plugin's name in
  bold, so it can never be taken for a message from Ocelot itself.
- Batch Rename no longer freezes the app on a regular expression that
  takes long on the selected names: the preview is made in the background,
  a spinner shows while it takes, and the next change or Cancel stops it.
- Extract to Here and Extract All… no longer ask before an archive over
  1 GB; one that does not fit on the disk is still refused before
  anything is written.
- Extract to Here and Extract All… write straight into the new folder:
  an archive extracted onto another disk no longer takes room on the
  startup disk first, and is written once instead of twice.
- An archive entry that turns out larger than the archive lists now stops
  before the startup disk is full (1 GB is kept free), and what it wrote
  is removed. Quick Look, Open, Copy and dragging from an archive check the
  free space first, as Extract already did.
- 7z, rar and the other formats the system's own tool reads are extracted
  with that tool confined to its folder.
- Installing a plugin no longer turns it on through a consent left by an
  earlier plugin whose id differs only in letter case.

## 0.9.1 — 2026-12-16 (public beta)

- Moving items to another disk no longer risks losing them: an original
  is deleted only after its copy is there and has the same size.
  Otherwise the original stays where it was.
- Undoing a copy, an archive or an extraction now says that it went to the
  Trash; an untouched new folder, document or link is deleted outright.
  Deleting where there is no Trash says "will be deleted immediately".
- A file opened from a WebDAV or S3 server in another app no longer loses
  what you save. The save is listed in the new window Changes to Upload
  (Window menu) and goes to the server on Upload, or by itself with "Upload
  changes without asking". Ocelot first checks that nobody else changed
  the file on the server; if someone did, you choose between Replace and
  Upload as Copy. A changed copy is kept until it is uploaded or you move
  it to the Trash, and quitting with changes not uploaded asks first.
- The root of a disk, the system's folders, your home folder and the
  folders macOS makes in it and in its Library can no longer be moved to
  the Trash, deleted, moved or renamed. What is inside them can.
- Shorter menu and button labels in several languages, as long as the
  system's own: Delete Permanently in Russian, for one.
- Ocelot now speaks 34 languages, twenty-three of them new. The 11 it
  had: English, Ukrainian, Russian, German, French, Japanese, Simplified
  Chinese, Spanish, Brazilian Portuguese, Italian and Korean. The new
  ones: Latin American Spanish, Dutch, Polish, Traditional Chinese,
  Swedish, Turkish, Czech, Danish, Norwegian, Finnish, Hungarian,
  Romanian, Slovak, Croatian, Greek, Catalan, Vietnamese, Thai,
  Indonesian, Malay, Hindi, Arabic and Hebrew.
- In Arabic and Hebrew the window is mirrored, as the system's own apps
  are: the arrow keys, Back and Forward and the tab bar read from right
  to left.
- The command that moves items to the Trash is called Move to Trash
  instead of Delete.
- Return answers Cancel when you are asked to delete permanently or to
  replace an item on a disk without a Trash: those take a click.
- The welcome window advises keeping a backup: deleting permanently and
  changes on a server cannot be undone.
- Ocelot updates itself. Once a day, and from Ocelot ▸ Check for Updates…,
  it asks getocelot.app for the newest version, shows what changed, and
  with Install and Relaunch downloads it, checks it and reopens in the new
  version. Nothing is installed unless the update information is signed by
  the developer, the download matches it, and the new app is signed by the
  same developer and notarized by Apple. Settings ▸ General ▸ Check for
  updates automatically turns the daily check off; the request carries the
  versions of Ocelot and macOS and nothing else. Version 0.9.0 has no
  updater: install this version over it by hand once.
- The About box links to the terms on the website: the licence of each
  edition, what is and is not promised, and your rights as a consumer.

## 0.9.0 — 2026-12-14 (public beta)

- The first public release of Ocelot File Manager, a beta. Changes are
  listed here from this release on.
- Report problems and ideas in the repository's Issues; a vulnerability
  goes the private way described in SECURITY.md.
