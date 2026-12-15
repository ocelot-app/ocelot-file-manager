# Writing plugins for Ocelot File Manager

Plugins live in `~/Library/Application Support/OcelotFM/Plugins/<folder>/` and
consist of a `manifest.json` plus an entry: `main.js` for the JavaScript runtime
(`"runtime": "javascript"`, tier A) or an executable for the process runtime
(`"runtime": "process"`, tier B). Enable them in Settings ▸ Plugins; enabling =
consenting to the listed permissions. Full design: `PLUGINS.md` in the repo root.
The host API is currently 0.9. The guide for plugin authors is in
[docs/plugins](../docs/plugins/README.md).

## Demos in this folder

| Folder | Runtime | Shows |
|---|---|---|
| `open-in-terminal/` | JavaScript | context-menu and tab-menu commands (`tabMenu`), `ocelot.openInApp` with `app.open` |
| `git-status/` | JavaScript | a badge column fed by one `git status` per folder (`ocelot.provideColumn`); kept fresh by `refreshWhenChanged` and a Refresh command with `ocelot.invalidateColumn` |
| `checksum/` | process (Swift) | JSON-RPC over stdin/stdout; build and protocol notes in its `README.md` |

To try a JavaScript demo, choose Settings ▸ Plugins ▸ Install Plugin… and
pick its folder, or copy the folder into the Plugins folder above and press
Reload All. To share a plugin, pack its folder as a `.ocelotplugin` package
(`ditto -c -k --keepParent git-status git-status.ocelotplugin`): a double-click
installs it ([Publishing](../docs/plugins/publishing.md)).

## manifest.json

```json
{
  "id": "dev.example.my-plugin",
  "name": "My Plugin",
  "version": "1.0.0",
  "runtime": "javascript",
  "hostAPI": { "min": "0.9", "max": "1" },
  "permissions": ["process.spawn:git", "selection.read", "file.readText", "openURL"],
  "commands": [
    { "id": "my.command", "title": "Do Something",
      "placement": "contextMenu",
      "availability": { "minSelection": 1, "schemes": ["file"], "utTypes": ["public.image"] } }
  ],
  "columns": [ { "id": "my.column", "title": "Mine", "width": 80 } ],
  "entry": "main.js"
}
```

- Unknown permission strings make the plugin *incompatible* (listed, never loaded).
- `availability` is evaluated by the host; your code is never called for menu
  validation. Keys: `minSelection`, `maxSelection`, `schemes`, `utTypes`,
  `requiresWritableDirectory`. Inside an archive commands are disabled unless
  `schemes` lists `"archive"`.
- `placement`: `contextMenu` (Extensions section of the right-click menu),
  `pluginsMenu` (the Plugins menu) or `tabMenu` (right-click on a tab; needs
  `"minSelection": 0`).
- Columns: `width` (default 80), `"badge": true` to also draw the value's symbol
  on the item's icon; `"type"` (`text`, `number`, `size`, `date`, `badge`)
  and `"defaultVisible": false`. A hidden column is never asked
  for values.

## main.js

```js
ocelot.onCommand("my.command", function (ctx) {
  // ctx = { selectionPaths, directoryPath, paneID, surface: "selection" | "tab" }
  var out = ocelot.spawn("git", ["status", "--short"], ctx.directoryPath); // {status, stdout, stderr?, truncated?, error?}; cwd: the folder or a selected path only
  var text = ocelot.readText(ctx.selectionPaths[0]);                        // selection only, ≤ 1 MB
  ocelot.openURL("https://example.com");                                    // http(s)/mailto only, ≤ 2 048 characters
  ocelot.openInApp("com.apple.Terminal", ctx.directoryPath);                // "app.open:<bundle id>"; folders of the context only
  ocelot.notify("Title", "Body");                                           // a notice in the window; a third argument "warning" makes it one
  ocelot.log("info", "done");
  console.log("also goes to the plugin log");
  ocelot.storage.set("lastRun", String(Date.now()));                        // the plugin's own storage.json, strings only
  var last = ocelot.storage.get("lastRun");                                  // null when unset; keys() lists, remove(key) deletes
  ocelot.invalidateColumn("my.column", ctx.selectionPaths);                 // my values for these paths changed (all paths without the array)
});

// manifest column: { "id": "my.column", "title": "Mine", "refreshWhenChanged": [".git/index"] }
// → when that file (looked up from the folder upwards) changes, the host drops this column's values; no code needed
ocelot.provideColumn("my.column", function (paths, ctx) {
  var values = {};                                 // path → string, number, {symbol, color} or null
  paths.forEach(function (path) { values[path] = path.length; });
  return values;
});
```

Rules enforced by the host: every API call checks the manifest grant; a command
has 10 s, a column batch 2 s (at most 2 000 paths), a spawned tool 8 s and
1 MB of output per stream; three strikes (exception, timeout, denied call)
disable the plugin; a hung script marks the plugin unresponsive until Reload
All. Plugins cannot bind keyboard shortcuts. A column provider is a lookup:
`notify`, `openURL`, `openInApp` and `invalidateColumn` throw from one.
`invalidateColumn` names only your own columns, at most 10 times a second.
Storage keys are 1–256 characters, a value 64 KB, the store 1 000 keys / 1 MB.

Spawned tools run in the plugin's sandbox, exactly like a
process plugin: they write only to `$OCELOT_PLUGIN_DATA` and `$TMPDIR`, have
no network without `"network.client"`, cannot open other apps (use
`ocelot.openInApp` with `"app.open:<bundle id>"` for that) and are found in
the system folders, `/usr/local/bin` and `/opt/homebrew/bin` only — never
in your `$PATH`. A shell or an
interpreter stays inside too; the consent list in Settings marks such tools.
Tools that save through the user's temporary folder regardless of `$TMPDIR`
(ImageIO's `sips`) cannot write under the sandbox.

Process plugins (tier B) run under a Seatbelt sandbox (PLUGINS.md §4.1): they
may write only to `$OCELOT_PLUGIN_DATA` (persistent, per plugin) and `$TMPDIR`
(per plugin; `/tmp` is not writable, so avoid tools that hard-code it). Their
own folder is the working directory and is read-only. Keychains, `~/.ssh`,
mail, messages and browser profiles are unreadable. Outbound network needs
`"permissions": ["network.client"]`.
