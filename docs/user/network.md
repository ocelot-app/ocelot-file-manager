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

Go ▸ Connect to Server… opens a sheet. Above the form, "Nearby" lists the
computers found on the local network and "Recent Servers" the addresses
used before, each with "Forget". The form has a kind picker:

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

A server browses like a folder. Quick Look and Open download the file;
copying to and from a local folder uploads and downloads with progress;
rename and move within the server are one Undo step each; New Folder and
New Document work; search narrows the folder by name. Large downloads go to
a file, not to memory. A folder download stops at 32 levels and 100 000
items, so a server that never ends its listing cannot fill the disk.

A server has no Trash: Delete asks and is permanent.

A folder on a server that holds two names that look the same says so in a
warning above the tabs, since one of them would hide the other on your disk.

A server may also keep apart two names that a Mac stores as one, such as
`Report.pdf` and `report.pdf`. Copying such a folder to your Mac brings
both: the second one gets a free name (`report 2.pdf`), and a notice above
the tabs says which items were copied under new names.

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
