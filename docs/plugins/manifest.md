# The manifest

`manifest.json` is the only thing the app reads to build its menus and
columns. The plugin itself starts later, at the first command or column
call. A manifest the app cannot accept makes the plugin *incompatible*: it
is listed in Settings ▸ Plugins with the reason and never loaded.

```json
{
  "id": "com.example.git-status",
  "name": "Git Status",
  "version": "1.1.0",
  "runtime": "javascript",
  "hostAPI": { "min": "0.9", "max": "1" },
  "permissions": ["process.spawn:git"],
  "commands": [
    { "id": "gitstatus.refresh", "title": "Refresh Git Status",
      "placement": "pluginsMenu",
      "availability": { "minSelection": 0, "schemes": ["file"] } }
  ],
  "columns": [
    { "id": "gitstatus.state", "title": "Git", "width": 56, "badge": true,
      "refreshWhenChanged": [".git/index"] }
  ],
  "entry": "main.js"
}
```

## Keys

**`id`**: letters, digits, `.`, `_` and `-`, up to 128 characters, not
starting with a dot. Reverse-DNS form keeps it unique. Case does not make
two ids different: a plugin whose id differs from an installed one only in
case (`com.example.Tool` beside `com.example.tool`) is not loaded, because
both would get the same data folder. The app knows every
command and column by its owner, as `plugin:<id>/<command id>`, so two
plugins may use the same short command or column ids without one answering
for the other.

**`name`** (up to 128 characters) and **`version`** (up to 64) are shown in
Settings ▸ Plugins.

**`runtime`**: `"javascript"` or `"process"`.

**`hostAPI`**: the range of host API versions the plugin works with, as
semantic versions. The current version is 0.9, the one the first release
ships with. Declare `"min": "0.9", "max": "1"`: this version and every
1.x. A plugin outside its range is listed as incompatible, with the
reason.

**`permissions`**: a list of the strings on the [Permissions](permissions.md)
page. An unknown string makes the manifest incompatible. A change to the
list disables the plugin until the user enables it again.

**`commands`**: up to 64 entries, each with

- `id`: same grammar as the plugin id, unique within the plugin;
- `title`: up to 128 characters, shown in the menu as it is;
- `placement`: `contextMenu` (the Extensions section of the right-click
  menu on items and on the empty area), `pluginsMenu` (the Plugins menu in
  the menu bar) or `tabMenu` (the right-click menu of a tab; needs
  `minSelection: 0`, since a tab has no selection);
- `availability`: when the command applies. The app evaluates it; the
  plugin is never asked. A right-click menu leaves out a command whose
  rule is not met; the Plugins menu shows it dimmed.
  - `minSelection` (default 1) and `maxSelection`: how many items must be
    selected. 0 lets the command run on the folder itself.
  - `schemes`: `["file"]` for files on disk, `["archive"]` inside archives,
    a server's scheme (`davs`, `dav`, `s3`) on that kind of server. Without
    it, any provider; but anywhere other than a folder on disk the command
    is disabled unless that scheme is listed, because the paths there are
    not files on disk.
  - `utTypes`: at least one selected item conforms to one of these
    uniform type identifiers, for example `public.image`.
  - `requiresWritableDirectory`: the shown folder must be writable.
  - At most 32 schemes and 32 types, each up to 255 characters.

**`columns`**: up to 16 entries, each with `id`, `title`, `width` (20 to
1000, default 80), and optionally `badge`, `type`, `defaultVisible` and
`refreshWhenChanged`, described on the [Columns](columns.md) page.

**`entry`**: the file beside the manifest that is the plugin: `main.js` for
a script (a regular file of at most 4 MB) or the name of an executable for a
process plugin. A link is not accepted.

## What makes a manifest incompatible

A key the app does not understand is ignored; a key it understands and
cannot accept makes the plugin incompatible. The list, so the log line makes
sense: an unknown permission; a `hostAPI` range the app is outside of; an
empty id or one that breaks the grammar; an id another plugin folder
already uses; a name or title over 128 characters or a version over 64;
more than 64 commands or 16 columns; a command or column id declared twice;
a column width outside 20 to 1000; an availability rule with more than 32
schemes or types; an invalid `refreshWhenChanged` entry; an `entry` that
names a path rather than a file beside the manifest, is not a regular file,
or, for a process plugin, is not executable; `app.open` in a process
plugin's permissions.

A manifest the app cannot read at all is not listed: malformed JSON, a
missing required key, an unknown `runtime`, an unknown column `type` or
command `placement` (`menuBar` is accepted and treated as `pluginsMenu`),
a file over 1 MB or a link in place of the file. The folder is skipped
until the manifest is fixed and Reload All pressed.
