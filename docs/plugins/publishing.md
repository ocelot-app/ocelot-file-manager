# Publishing a plugin

## What to ship

A plugin package: the plugin's folder (`manifest.json`, the entry —
`main.js` or the built executable — and whatever else it needs) as a zip
named `<name>.ocelotplugin`. Make it from the folder with

```bash
ditto -c -k --keepParent MyPlugin MyPlugin.ocelotplugin
```

and publish it wherever you keep your projects; there is no plugin store.
A double-click on the package opens it in the app's installer. The
extension also keeps a browser that unpacks downloaded zips from turning
the package back into a folder. The installer takes a plain zip or the
folder as well (Settings ▸ Plugins ▸ Install Plugin…), and a folder copied
into `~/Library/Application Support/OcelotFM/Plugins/` loads after Reload
All. Any case of the extension works, so does a package kept on a FAT or
exFAT drive.

Install Plugin… shows the plugin's name, version and permissions before
it puts anything in place, and installs it turned off. It looks for
`manifest.json` at the top of the folder, package or zip, or in the only
folder there (a package made from the plugin's folder holds that folder). It refuses
a plugin that holds a link, or something that is not a file or a folder,
more than 1 000 files, more than 64 MB or folders nested more than 16
deep, and a zip with a password. Hidden files (`.git`, `.DS_Store`) and
the `__MACOSX` folder a Mac adds to zips are left out. A newer version
with the same `id` replaces the installed one: the old folder goes to the
Trash, and the plugin's data (`$OCELOT_PLUGIN_DATA`) stays. It stays on
when it asks for exactly the permissions the user allowed before.

A package keeps each file's executable bit, so pack the built process
plugin as it is; a folder copied through a FAT drive or some cloud folders
loses it. A file downloaded from the internet keeps the mark that says so,
after unpacking too, and macOS checks an executable carrying it the way it
checks any downloaded program: sign and notarize a process plugin you
publish, or macOS may refuse to start it.

A process plugin ships as a built executable. Build it for the Macs your
users have and give it the executable bit; the app refuses an entry that is
a link or not a regular file. The plugin's folder is read-only at run time,
so nothing in it may need writing: write to `$OCELOT_PLUGIN_DATA` instead.

## Versions

Raise `version` with every release; Settings shows it. Keep
`"hostAPI": { "min": "0.9", "max": "1" }` (the [Manifest](manifest.md)
page) to accept this version and every 1.x release. The app lists a plugin outside the range as incompatible instead
of loading it, so a wrong `min` costs you users and a wrong `max` costs
them the plugin after their next update.

A change to the permissions list disables the plugin on the user's Mac
until they enable it again and see the new list. Mention it in your release
notes. An update installed with Install Plugin… that keeps the permissions
stays on; one copied over the old folder by hand starts off, because the
app sees files the user has not agreed to.

## Permissions

Ask for what the plugin uses. The consent screen lists every permission with
an explanation, and marks tools that can run any program; a plugin that
asks for `sh` to run one command will be trusted less than one that names
the tool.

## Licence

A plugin that talks to the app only through the documented plugin API may
use any licence, open or closed: the app's own licence, the GNU GPLv3,
comes with the [Ocelot Plugin Exception](../../PLUGIN_EXCEPTION.md), which
says so. The demo plugins and SDK notes in `PluginSDK` are under the MIT
licence, so you can start from them without conditions.

## Naming

Say that your plugin is "a plugin for Ocelot File Manager". The names
"Ocelot" and "Ocelot File Manager" and the app icon are not licensed for
other products, so do not name a plugin "Ocelot <Something>" or present it
as made or endorsed by the app's author. A plugin's own name and icon are
yours.
