# Security

## Reporting a vulnerability

Report it privately through the repository's security advisories ("Report a
vulnerability" under the Security tab), not in a public issue, and give the
maintainer time to fix it before you publish. Describe how to reproduce it;
a crafted file, archive, manifest or server reply attached to the report is
the fastest way. You will get an answer from the maintainer, and reporters
are credited in the release notes if they wish.

## What counts

The following are treated as security issues:

- The app reads, writes, moves or deletes something it was not asked to: a
  copy that lands outside its destination, an archive entry extracted
  outside the folder, a Replace that trashes an item other than the one the
  sheet showed, a drag crafted by another app that names other files.
- A plugin, or a tool it runs, reaches past its sandbox: writes outside its
  data folder, uses the network without `network.client`, reads another
  plugin's data, a keychain or a browser profile, or acts in the app's name
  through Apple Events, the pasteboard or a privacy prompt.
- A password goes anywhere but the server it was entered for, or over an
  unencrypted connection the user did not allow.
- A crafted archive, listing, manifest, server reply or file name crashes
  the app, hangs its window or fills the disk.
- The app installs, as an update, anything its developer did not publish,
  or an older version than the one running.

## By design

Each protection the app has, with the test that checks it, is listed in
[docs/SECURITY_FEATURES.md](docs/SECURITY_FEATURES.md).

Knowing what the app does on purpose makes reports easier to judge:

- The app has no analytics. By itself it makes one request, the daily
  check for a new version on getocelot.app, which carries the versions of
  the app and of macOS and can be switched off; every other connection goes
  to the servers and shares the user names.
- An update is installed only when its description is signed with the
  developer's key, the download matches that description, and the new app
  is signed by the developer who signed the running copy and notarized. A
  copy built from the source code does not update itself. Where macOS asks
  for an administrator's password, the app is copied to a folder only root
  can open and checked there once more before it is installed.
- Passwords are kept in the Keychain and nowhere else.
- JavaScript plugins run inside the app's process, each in a context of its
  own, and reach the system only through permission-checked calls. Process
  plugins and every tool a plugin starts run under a sandbox profile written
  per plugin, which limits writes, the network and system services and
  leaves most reads open. The rules are in [PLUGINS.md](PLUGINS.md),
  section 4.
- Entries of an archive that escape their folder or lie about their size or
  checksum are refused, one by one. The app writes into an archive only a
  file that the user opened from it, changed and agreed to put back.
- Operations can be undone, except Delete Permanently, a deletion where
  there is no Trash, and deletes, uploads and copies on a server. Undo trusts
  its records only while they still describe what is on disk.

## Supported versions

Each major version of Ocelot File Manager receives security fixes for at
least two years after its release, free of charge, whether you bought it or
built it from source. A fix ships in the next release of that major
version; there is no other long-term branch.
