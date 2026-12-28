# Working with files

## Copy, move, paste

⌘C copies the selection, ⌘X cuts it, ⌘V pastes it into the folder on screen.
Cut items are moved on paste, copied items copied. Drag and drop works
between panes, the sidebar and other apps: a drag within one disk moves the
items, a drag to another disk copies them, ⌥-drag always copies and ⌥⌘-drag
makes an alias. ⌥-drag into the folder the items are in puts a copy beside
each, as Duplicate does; without ⌥ such a drag does nothing. An alias needs
an original on a disk: with ⌥⌘ held, items of an archive or a server cannot
be dropped. Release the keys to copy them. Items dragged in from another app
are always copied. A move to another disk is a full copy followed by the
removal of the original; if the copy fails or you cancel, the original stays
untouched. Before an original goes, its copy is checked to be there with the
same size; a file whose copy does not match stays where it was, and you are
told how many stayed. So does a file another app changed during the move.
Pipes, sockets and devices are not files to copy: they are left out and
named in the report.

Every operation shows its progress in the status bar with a Cancel button.
The bar counts items, and a large file moves it while it copies, with its
bytes shown.

**Name clashes** are asked about one at a time. The sheet shows the item
already there beside the one arriving, marks which is newer and which is
larger, and offers Skip, Replace and Keep Both; for folders also Merge, with
a choice of what to do with the files that exist in both. "Do the same for
the other N" answers the rest at once. Return keeps both (for folders:
merges) and never replaces. When a move merges two folders, the source
folder is removed once it is empty; Undo makes it again, with its tags, icon
and permissions. Stop cancels the whole operation before anything
is touched.

Replace moves the old item to the Trash, and Undo brings it back; the sheet
says so above the buttons. The new item is copied whole first, so a copy that
fails or is cancelled leaves the old one in its place. On a disk without a
Trash the sheet does not say it: Ocelot asks before it deletes the old item
permanently. If the item at that path
changed while the question was on screen (swapped, rewritten, removed), it
is left alone and reported.

**Keep Both** names the arriving item "name 2", then "name 3", as the system
file manager does. A file listed twice on the clipboard is copied once.

## Undo

Every operation is one Undo step (⌘Z), whatever its size: a paste of a
thousand files comes back as one step, so does a merge, a rename or a change
of permissions. Redo is ⇧⌘Z or ⌘Y. The Edit menu names the step ("Undo
Move"), and so does the tooltip of the Undo button once you add it to the
toolbar.

Some things have no Undo: Delete Permanently, a deletion on a volume without
a Trash, and, on servers browsed through the app's own clients, a delete, an
upload or a copy.

Undoing a copy, a paste, a duplicate, a new archive or an extraction moves
what it made to the Trash, and the window says so: anything you added to it
since is there too. A new folder, document or link that you have not
touched since (an empty folder, a document not edited) is deleted outright
instead, with no note, and with nothing to redo. On a disk without a Trash
only those untouched ones can be undone; anything else stays where it is.

Undo is unavailable while an operation runs. A copy or move started while
one runs waits its turn (up to eight; the status bar shows how many wait);
Batch Rename and a transfer to a server are refused until it finishes. Undo
of a move leaves alone a file
that has taken the original place since; Undo of a Replace brings the old
item back under its own spelling.

Quit while files are copied, moved, deleted, renamed, extracted or
compressed asks first (Cancel or Quit Anyway). If you quit anyway, the
operation stops: the items it finished stay, the rest is not done, and the
operations that wait do not start. A move to another disk
removes the originals only after the whole copy is there.

## Rename

F2, ⇧⌘R or Rename in the context menu starts a rename; so does a click on
the name of an item that is already selected, after a short pause. A
double-click never renames: it opens. The name is selected without its
extension; Return confirms, Esc cancels. A rename that changes only the case
of letters ("file" to "File") works on the usual case-insensitive disks. A
rename that trips on a locked item asks "Unlock and Continue", "Skip Locked
Items" or "Cancel"; Undo locks the item again.

## Batch Rename

With two or more items selected, F2, ⇧⌘R, or "Rename N Items…" in the File
menu and the context menu opens Batch Rename; one item keeps the inline rename. Search
results work too, even when they come from several folders. Choose one of
four modes:

- **Replace Text**: every occurrence of the Find text becomes the Replace
  text. Tick "Regular expression" to use a pattern: `IMG_(\d+)` with
  `Photo-$1` turns `IMG_0042.jpg` into `Photo-0042.jpg`: `$1`, `$2`… put
  back what the groups in parentheses found. In a pattern `\d` is a digit,
  `.` any character, `+` one or more of what stands before it, `^` the
  start and `$` the end of the name; `\.` is a dot itself. The ⓘ beside the
  checkbox opens this page. A pattern that is not valid is named under the
  field.
- **Add Text**: text before or after the name.
- **Format**: the name becomes your text and a number: Name and Index
  (`Trip 1`), Name and Counter (`Trip 00001`) or Name and Date (`Trip
  2026-11-10 at 14.05.09`, the moment the sheet opened; items that would
  share it get `2`, `3`). The number goes after or before the text and
  starts where you say. With no text, the number or date goes beside the
  current name: `Untitled.txt` becomes `Untitled 00001.txt`.
- **Change Case**: UPPERCASE, lowercase or Title Case.

The rules change the name without its extension: `Photo.jpg` keeps `.jpg`,
an app keeps `.app`, a folder's whole name is its name.

Below the rules, every item is listed "old → new" as you type; items that
keep their name are dimmed. A row turns red with its reason when the new
name can't be used: it is empty (`Photo.jpg` → `.jpg`), contains `/` or
`:`, is too long, starts with a dot (the item would hide), or is taken by
another item of the batch or by an item already in that folder. Names count
as taken the way the disk compares them: `File.txt` and `file.txt` are one
name on the usual case-insensitive disks. Rename stays grey while any row
is red. One sheet takes up to 10,000 items.

Names can trade places: swapping `1-2.txt` and `2-1.txt`, or shifting
`1.txt`, `2.txt`, `3.txt` up by one, just works. Where items swap, one of
them waits under a temporary name, `<old name>.ocelot-renaming`, for a
moment; should the Mac stop right then, that file is still there under its
old name, easy to recognize.

The renames run with progress and Cancel in the status bar. An item that
has vanished or can't be renamed is reported and the others go on. The
whole batch is one Undo step, "Undo Batch Rename", and the renamed items
stay selected under their new names. Links are renamed, never the items
they point to.

## New folders and documents

⇧⌘N creates a folder, selected and in rename. File ▸ New (also in the
context menu of the empty area) creates a document right in the folder:
Text, Markdown, Rich Text, Document (.docx), Spreadsheet (.xlsx) or
Presentation (.pptx). The three office files are minimal valid packages that
open in the usual apps and in Quick Look. The new file is named "Untitled"
with the right extension, then "Untitled 2", and starts in rename. One Undo
removes it (to the Trash once you have edited it).

New ▸ Templates lists your own templates: any file or folder you put into
`~/Library/Application Support/OcelotFM/Templates` (up to 50 are shown),
copied as it is. "Open Templates Folder" creates the folder and opens it.
New is unavailable in read-only folders and inside archives.

File ▸ Duplicate (⌘D) copies the selection beside the original.

## The Trash

⌘⌫ or ⌫ moves the selection to the Trash. The app asks first ("Move “name”
to the Trash?") until you tick "Do not ask again"; Settings ▸ General ▸ "Ask
before moving items to the Trash" brings the question back. Dropping items
on the Bin in the sidebar does not ask. Undo brings the items back.

Some folders never go: the root of a disk, the system's own folders
(Applications, Library, System, Users and the rest at the top of the
startup disk), your home folder and the folders macOS makes in it
(Desktop, Documents, Downloads, Library, Movies, Music, Pictures, Public).
Moving one to the Trash, deleting, cutting, moving or renaming it is
refused at once, before any question, and their context menu does not offer
it; what is inside them is yours to change. Copying them is allowed.

⇧⌘⌫ (File ▸ Delete Permanently…) always asks and cannot be undone. On a
local disk the whole selection is checked first: if one item may not be
deleted, such as a locked file deep inside a folder, nothing is deleted and
the item is named. A volume
without a Trash of its own, such as some network shares, offers the
permanent deletion instead of the Trash. Servers browsed through the app's
own WebDAV and S3 clients have no Trash either: Delete there is permanent and
asks first.

## Locked items, flags, tags, icons

**Lock / Unlock** is in the File menu; Properties ▸
Flags has the Locked checkbox beside Hidden and Hide extension. A move or
deletion that meets a locked item asks what to do, as a rename does.

**Tags** are the system's own: the colour tags appear as dots beside the
name in the list and the icon views; named tags appear in the Tags column
and in the sidebar. Properties ▸ Tags shows the item's tags as chips, with a
"+" that opens a picker: the seven colour tags, a field for a name (Return
adds it) and suggestions from the tags used recently and in the folder.
Tags set by other apps show up in the list within a couple of seconds.

**Folder icons.** Properties ▸ "Change Icon…" puts a picture of your own on
a folder; "Remove Custom Icon" takes it off. Both are one Undo step.

**File icons.** Settings ▸ General ▸ File icons chooses between the system's
icons, "Mixed" (the default: source code, configuration files, logs and
files no app opens get an icon by type, with the logo of the language or
tool where one exists) and "By type" for every file.

## Aliases and links

The app creates aliases, never symbolic links by itself: Make Alias (⌃⌘A),
Paste Alias and ⌥⌘-drag. "Paste as Symbolic Link" in the Edit menu and the
empty-area menu creates a symbolic link to each copied item, pointing at its
full path; one Undo removes them all.

A link shows its target's icon with an arrow, and its target's kind and
size. A link to a folder sorts with the folders, opens at the link's own
path (Up returns to the link and selects it) and expands in the sidebar
tree, except a link that points back at one of its own ancestors. A broken
link is dimmed; opening it asks "Move Link to Trash" or "Edit Link Target…". An
alias follows its original when the original is moved.

Properties show the link type (Symbolic link or Alias), the original (click
it for Show Original) and "Edit Link Target…": a text field for a symbolic
link, a file panel for an alias. Both are undoable.

## Open With and default apps

The context menu's Open With lists the apps that open the file and ends with
"Other…" for any app, once. Properties show "Open with:" for a file: pick an
app and press "Use for All .pdf files" to make it the default for the whole
type, system-wide; macOS may ask you to confirm. One Undo brings back the
previous app.

File ▸ Show in Finder (and its toolbar button) is offered for files on
disk; the context menus leave it out. The Services menu of other
apps gains "Open in Ocelot" and "Reveal in Ocelot"; see [Getting
started](getting-started.md).

## Compress

"Compress" in the context menu makes a zip archive beside the selection:
"name.zip" for one item, "Archive.zip" for several. Cancelling leaves no
half-written archive. Everything else about archives is on the
[Archives](archives.md) page.

## Properties

⌥⌘I opens the Properties panel for the selection, or for the folder on
screen when nothing is selected. It shows the size (a folder's size counts
up live), the dates, the kind, the mode in `rw-r--r-- (644)` form, Flags,
Sharing & Permissions (see [Permissions](permissions.md)), Tags, Open With
and, for a link, the original. A selection of several items shows what they
share; a change applies to all of them.

Properties in the context menu of a folder in the sidebar shows that folder
and leaves the selection alone. The panel follows your last choice: click
anything in the file area, even the item selected already, and it shows that.

Flags and permissions are not written as you click: a bar under the section
counts the pending changes, Reset discards them, Apply lists them, asks, and
writes them as one Undo step. Showing other items drops unapplied changes.

## Names with hidden characters

A file name may contain an invisible character that reverses the letters
after it, so that a program passes for a picture ("photo‮gpj.app" reads as
"photo.jpg" in a plain text field). The app shows such a name in its real
order everywhere, and the list and Properties add a warning sign to it.
