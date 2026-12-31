# Archives

## Archives open as folders

A double-click on an archive opens it as a folder: zip, jar, war,
tar and its compressed forms (tgz, tar.gz, tbz, tbz2, tar.bz2, txz,
tar.xz), 7z, rar, cpio, xar and iso. Inside, the path bar, tabs, Quick Look, Open,
Copy, drag-out and name search work as in any folder; the sidebar tree
shows archives among the folders when Settings ▸ General ▸ "Show archives
as folders in the sidebar tree" is on. Open on a file inside an archive
extracts a copy and opens that.

Properties name an archive by its format ("Archive (ZIP)", "Archive
(TAR.GZ)") and, inside one, say "read-only". Ocelot itself changes nothing
inside an archive: New, Rename, Move to Trash and Paste are unavailable
there, and plugin commands are disabled unless the plugin says it handles
archives. The one change it makes is to put back a file that you opened
and changed (below).

## A file you open and change

Open on a file inside an archive gives the other app a copy. When you
save the copy, Ocelot asks one time: "“contract.docx” was changed. Update
it in “documents.zip”?"

- **Update** writes the file into the archive. Later saves of that file go
  into the archive without a question until you quit Ocelot. The update
  shows in the operations list and can be cancelled.
- **Don't Update** leaves the archive as it is and gives up that save. The
  next Open from the archive gives a fresh copy. If you go on and save the
  same copy again, Ocelot keeps the new save and does not interrupt you: it
  asks when you open the file from the archive again, or at the next launch.

Ocelot asks when the file is quiet for two seconds, so an app that saves
several times makes one question. If you do not answer, or you save while
Ocelot is not open, the question comes at the next launch. A changed file
that waits for your answer is never deleted and never goes to the Trash;
it is kept in Ocelot's own data folder, which macOS does not clear.

How the archive is written:

- Ocelot builds the new archive in a hidden folder beside the old one,
  checks it, and then puts it in the old one's place in one step. The
  check reads the new archive, makes sure that every other item is there
  and did not change, and compares the new item with your file. If
  something fails, or you cancel, the old archive stays as it was.
- The update needs free space for a second copy of the archive, and for
  tar.gz, tar.xz and tar.bz2 also for its unpacked content.
- zip, jar, war and tar with its compressed forms: every other item is
  copied as it is, byte for byte.
- The archive keeps its tags, permissions and creation date; its
  modification date becomes the time of the update.
- A file that the app makes beside your file (a lock file, a backup, an
  export) does not go into the archive.
- Only a file opened with Open is watched. A copy made for Quick Look,
  Copy or a drag is not.

When the archive cannot be updated, Ocelot says why and offers to save the
changed file in the archive's folder. The saved file gets a name that
replaces nothing ("contract 2.docx" when "contract.docx" is there). If
that folder cannot be written, Ocelot asks for another one. This happens
for:

- 7z, rar, cpio, xar and iso archives;
- a signed jar: an update would make its signature invalid. A jar without
  a signature is updated;
- an archive protected by a password (Ocelot never writes an unencrypted
  file into an encrypted archive);
- a read-only or locked archive, a read-only folder, not enough free
  space;
- an archive that was moved, renamed or deleted, or in which another app
  changed this item after you opened it;
- an archive that holds two items with the same name, a zip in several
  parts or one with data after its end, a damaged tar.gz, tar.xz or
  tar.bz2, a tar item stored as a sparse file.

## Extracting

"Extract to Here" in the context menu of an archive unpacks it beside
itself; "Extract All…" asks for a folder first. Both show progress with
Cancel and are one Undo step. They write straight into the new folder, so
extracting onto another disk needs room only there. Dragging or copying
items out of an archive, Quick Look and Open extract just those items into
a temporary folder on the startup disk; Ocelot removes what nobody changed
after a day. Copying a folder out of a 7z or rar
archive extracts it in one pass.

Every extraction checks the free space first and refuses what does not
fit. Cancelling one stops it and leaves no half-written files. An archive
entry the tool could not extract leaves nothing behind that could pass for
the real file.

## Passwords

A password-protected zip (both the classic ZipCrypto and AES encryption)
asks for its password once per session, the first time an entry is opened
or extracted. Encrypted 7z and rar archives are reported as unsupported.
A drag to another app cannot wait for the answer: enter the password, then
drag again.

## What the app refuses

Archives made to escape their folder or to lie about their contents are
refused entry by entry, never extracted outside the destination:

- names with `../`; a full path (`/Users/…`) loses its first `/` and is
  extracted inside the destination;
- entries whose declared size disagrees with their data, or whose checksum
  fails;
- truncated archives, and archives whose directory sits past the 64-bit
  limit (reported as corrupt);
- two entries that would be one file on a case-insensitive disk ("a.txt"
  and "A.txt"): both are refused rather than one overwriting the other;
- a file that has the name of a folder in the same archive ("docs" beside
  "Docs/guide.txt"): the archive is not extracted, and the message has both
  names;
- links, pipes and devices: listed, but not extracted.

Links, pipes, devices and names with `../` stay in the archive while the
other items are extracted. A message names what was left out, so that you
do not delete the archive too early.

A zip holding a file larger than 4 GB, made without the ZIP64 extension
as the system's own archiver makes it, lists that file smaller than it is.
Such a file is extracted whole; but if it keeps growing until only 1 GB is left on the
startup disk, the extraction stops and what it wrote is removed, so an
archive made to fill the disk cannot. On another disk it stops when that
disk is full.

## Compress

"Compress" in the context menu makes a zip archive beside the selection:
"name.zip" for one item (the name without its extension), "Archive.zip"
for several; a name already taken gets a number. Cancelling leaves no
half-written archive. The app writes zip only. An archive larger than 4 GB
or with more than 65,535 items has the ZIP64 records that other programs
need to open it.
