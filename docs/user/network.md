# Network and servers

Two ways to reach files on other machines:

- **Mounts** through macOS: SMB, AFP, NFS, FTP and WebDAV shares, mounted
  by the system and shown as volumes. Everything the app does with local files
  works on them.
- **The app's own clients** for WebDAV and S3 servers: saved in the sidebar
  under Network with their passwords in the Keychain, browsed without a
  mount.

Both are in every edition.

## Nearby computers

Network in the sidebar lists the file servers found on the local network.
macOS asks once whether the app may look for them; if you refuse, the list
says it cannot browse the local network and System Settings ▸ Privacy &
Security ▸ Local Network has the switch.

Click a computer to see its shared folders in the pane. The app connects
without asking when it can: with your account if the system holds one for
that computer, otherwise as Guest. A bar above the shares says how
("Connected with your account", "Connected as Guest", "Connected as name"
after Connect As…), and "Connect As…" signs in with
a name and password to see what that account may see; "Remember this
password in my keychain" saves it. The sign-in form appears by itself only
when the computer lets no guest in. A wrong name or password is reported
in the form.

A Mac that takes your Apple Account offers "Sign In with Apple Account…",
which opens the system's own window once; after that the app remembers the
computer's shares and shows them on the next visit ("Not connected. Open a
folder to connect."), and opening one connects it without a password. The
bar then says "Connected with your Apple Account".

Opening a share mounts it. The shares a computer's row opened stay inside
that row, with one disconnect button for all of them.

## Connect to Server (⌘K)

Go ▸ Connect to Server… opens a sheet with a kind picker at the top. In
Mount, under the address field, "Nearby" lists the computers found on the
local network and "Recent Servers" the addresses used before, each of which
can be forgotten. The kinds:

- **Mount**: an address for macOS to mount, such as `smb://server/share`,
  `afp://server`, `nfs://server/export`, `ftp://server` or
  `https://server/dav` (a WebDAV share mounted by the system).
  `smb://server` without a share shows the
  computer's shares in the pane. A `vnc://` address opens Screen Sharing
  (see [Share Screen](share-screen.md)).
- **WebDAV**: a name for the sidebar, the URL (for example
  `https://cloud.example.com/remote.php/dav/files/me/`), a user name and a
  password. Plain `http://` needs the checkbox "Allow an unencrypted (http)
  connection"; the password then travels in the clear.
- **S3**: a name, the endpoint (empty for the standard endpoint; `https://…`
  for a compatible server), the region (`us-east-1` by default), optionally
  the one bucket to show, the access key and the secret key.

A saved server appears under Network. Its context menu has "Edit Server…"
(leaving the password field empty keeps the saved one) and "Remove Server",
which removes the password with it and says so if that fails. Two servers cannot
share a name. Passwords are Keychain items named "Ocelot — <server>", so
they are easy to find in Keychain Access; the app sends a password only to
the server that was asked, never to a host a redirect points at, and never
over a downgrade to http.

## Browsing a server

A server browses like a folder. Quick Look and Open download the file
(what happens when the opened copy is edited is described under
[Editing a file opened from a server](#editing-a-file-opened-from-a-server));
copying to and from a local folder uploads and downloads with progress;
a rename is one Undo step; New Folder and New Document work; search narrows
the folder by name. Large downloads go to a file, not to memory. A folder
download stops at 32 levels and 100 000 items, so a server that never ends
its listing cannot fill the disk.

A server has no Trash: Delete (⌘⌫) and Delete Permanently… ask one
time and delete at once, with no Undo. Rename (F2, the context menu or a
slow second click on the name) renames one item. Batch Rename, Cut and
Duplicate are not offered on a server. The buckets of an S3 server are not
renamed or deleted here: use the storage's own console. To put an item into
another folder of the same server, use Copy and Paste, then delete the
original: a drag from one folder of a server to another is refused.

If a server could change only a part of a folder (a member is locked, for
example), the rename, move, copy or delete is reported as failed, with the
name of the first member that was left.

A folder on a server that holds two names that look the same says so in a
warning above the tabs, since one of them would hide the other on your disk.

A server may also keep apart two names that a Mac stores as one, such as
`Report.pdf` and `report.pdf`. Copying such a folder to your Mac brings
both: the second one gets a free name (`report 2.pdf`), and a notice above
the tabs says which items were copied under new names.

## Editing a file opened from a server

Open hands another app a copy of the server's file, kept on your Mac.
Saving in that app changes the copy, not the file on the server. Ocelot
watches the copy and never sends or drops a change without your word:

- **A save is listed, not uploaded.** A couple of seconds after the app
  has saved, the window **Changes to Upload** opens with the file in it.
  The server gets the change when you click **Upload** (or **Upload All**).
  Window ▸ Changes to Upload opens the same list at any time.
- **Upload changes without asking.** With this checkbox (in the window and
  in Settings ▸ General) every save goes to the server right away and a
  notice above the tabs says so. The question still comes when the file on
  the server has changed.
- **The server's version is checked first.** Before an upload Ocelot asks
  the server what version of the file it has and compares it with the one
  you opened. When someone else changed the file meanwhile, nothing is
  sent, and the row offers **Replace** (your version takes the file's
  place) or **Upload as Copy** (your version goes beside it under a free
  name such as `report 2.txt`; the server's file stays). Where the server
  supports it, the upload itself carries the condition "only if the file is
  still that version", so a change made in the last moment is refused by
  the server and shown the same way.
- **A file that is gone** from the server is put back by Upload as a new
  file, and only if nothing else has appeared under its name.
- **After an upload** the size the server reports is compared with what
  was sent; a difference is reported in the row.
- **A changed copy is never deleted by Ocelot.** A failed upload (no
  connection, no space, no permission) leaves it listed with the reason
  and **Try Again**. To give the changes up, choose **Move Changed Copy to
  Trash** from the row's menu: the copy goes to the Trash, the server's
  file is left alone.
- **Opening the file again** while its changes are not on the server opens
  your changed copy, not a new download, and shows the list.
- **A newer version opens as a copy of its own.** When someone changed the
  file on the server since you opened it, Open gives a second copy with the
  new version, and the first stays as it was. If you still have the first
  one open in an app and save it, Ocelot says that the server's file is
  newer and asks, as above.
- **Quitting** with changes that were not uploaded asks first (Review
  Changes… or Quit Anyway). The copies stay, and the next launch lists
  them again, as it does changes saved while Ocelot was not running.

The copies live in `~/Library/Application Support/OcelotFM/ServerFiles`.
One that was not changed is removed a day after it was last opened; one
with changes stays until it is uploaded or moved to the Trash.

What this does not cover:

- **How sure the version check is depends on the server.** Versions are
  compared by the server's version tag (ETag); a server that sends none is
  compared by size and modification date; a server that reports none of
  the three gives nothing to compare, and Upload replaces the file. A
  server that does not support conditional uploads is protected only by
  the check just before the upload: a change made by someone else in that
  instant would be replaced.
- **Only the opened file is watched.** Other files an app saves next to
  the copy (exports, linked files) are not uploaded. They are not deleted
  either: when the copy is cleaned up, a folder that holds anything else
  goes to the Trash.
- **Ocelot has to be running** to notice a save and to upload. An app that
  saves by itself (autosave) makes every save a new change; with "Upload
  changes without asking" each of them is uploaded.
- **Only Open keeps track.** Quick Look shows a read-only copy, so that an
  edit made there is refused by the app instead of being lost. A file
  copied or dragged from a server to a folder or another app is your own
  copy; changes to it are not offered for upload. A drag from one folder of
  a server to another is refused; use Copy and Paste.
- **Mounted shares** (SMB, NFS, AFP, and WebDAV mounted by macOS) are
  disks to every app: apps save straight to the server and none of this
  applies.

## Live updates

Folders on SMB shares update within a second or two when somebody else
changes them (the server sends change notifications), with a check every
30 seconds as a safety net. On NFS, WebDAV and AFP mounts, and on WebDAV
and S3 servers, the folder you are looking at is checked every second and
the other open folders every four seconds, with one small request instead
of a full listing. Nothing is checked while the window is hidden, minimized
or covered.

## Slow or vanished servers

A listing on a network volume runs off the main thread with a 30-second
limit. After one and a half seconds the pane says "Waiting for the
server…"; after the limit, "Server Not Responding" with Retry and
Disconnect. Connecting to a server that never answers gives up after a
minute. A saved session that opens on a share of a computer that is off
does not hold up the launch: the window opens at Home and a banner says
which folder was skipped.

## Disconnecting and ejecting

⌘E, the eject button in the sidebar and Eject in a volume's context menu
unmount a share or a disk; shares say Disconnect. The window does not wait
while a slow volume is unmounted. Every volume except the startup disk can
be ejected.
