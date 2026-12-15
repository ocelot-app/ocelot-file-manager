# Plugins for Ocelot File Manager

A plugin adds commands to the context menus and the Plugins menu, columns to
the list view and badges to icons. Its code is never loaded into the app as
a library, so a plugin that fails becomes a disabled plugin, not a lost file
operation.

There are two kinds:

- **JavaScript plugins**: a `main.js` run by the app's JavaScript engine
  inside the app's process, one isolated context per plugin. A script gets
  only what the app hands it: the paths it was asked about, the tools its
  manifest names, its own storage. For commands, columns, badges and light
  integrations.
- **Process plugins**: an executable you build in any language, started by
  the app in a sandbox and talking JSON-RPC over stdin and stdout. For heavy
  work: hashing, indexing, tools that already exist.

A process plugin and every tool a script runs work under that sandbox. It
keeps them to the plugin's own folders for writing and to the network only
with permission, but they can read what the app can, apart from the list in
[Permissions](permissions.md).

| Page | What it covers |
|---|---|
| [Manifest](manifest.md) | Every key of `manifest.json`, the limits, what makes a manifest incompatible. |
| [Permissions](permissions.md) | What each permission grants, what the consent means, the sandbox every tool and process runs in. |
| [JavaScript plugins](javascript.md) | The `ocelot` API: commands, columns, tools, files, links, notifications, logging. |
| [Process plugins](process.md) | Building, installing, the protocol, the lifecycle. |
| [Columns and badges](columns.md) | Values, types, caching, invalidation, refresh triggers. |
| [Storage](storage.md) | Where a plugin keeps data between runs. |
| [Debugging](debugging.md) | Settings ▸ Plugins, the log, strikes and the disabled states, the sandbox self-test. |
| [Publishing](publishing.md) | What to ship, versions, licences, naming. |

The design behind all this, with the reasons, is in [PLUGINS.md](../../PLUGINS.md).
Three working plugins to copy from are in [PluginSDK](../../PluginSDK/README.md).

## Your first plugin in ten minutes

1. Make a folder for it:

   ```
   ~/Library/Application Support/OcelotFM/Plugins/hello/
   ```

2. Put a `manifest.json` in it:

   ```json
   {
     "id": "com.example.hello",
     "name": "Hello",
     "version": "1.0.0",
     "runtime": "javascript",
     "hostAPI": { "min": "0.9", "max": "1" },
     "permissions": ["selection.read"],
     "commands": [
       { "id": "hello.say", "title": "Say Hello",
         "placement": "contextMenu",
         "availability": { "minSelection": 0 } }
     ],
     "columns": [],
     "entry": "main.js"
   }
   ```

   `minSelection: 0` lets the command appear on the empty area of a folder
   as well as on a selection. Such a command sees the selected paths only
   with `selection.read`; a command that needs a selection gets them
   without asking.

3. Put a `main.js` beside it:

   ```js
   ocelot.onCommand("hello.say", function (ctx) {
     ocelot.notify("Hello", ctx.directoryPath + ": " + ctx.selectionPaths.length + " selected");
   });
   ```

4. Open Settings ▸ Plugins, press Reload All and enable "Hello". (A plugin
   kept elsewhere goes in with a double-click on its `.ocelotplugin`
   package, or with Install Plugin… in the same pane as a package, folder
   or zip.) Enabling a
   plugin means agreeing to the permissions it lists; this one asks to see
   the selection.

5. Right-click in any folder: "Say Hello" is in the last group of the
   context menu. The toast shows the folder and how many items were
   selected.

From here, copy one of the demos: "Open in Terminal" (two commands, one
for the tab menu), "Git Status" (a badge column fed by one `git status`
per folder) or "Checksum" (a process plugin in Swift). Each plugin has a
log in Settings ▸ Plugins; `console.log` writes to it.
