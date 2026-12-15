// Ocelot demo plugin (tier A, JavaScript).
// The host calls the handler with a plain object:
//   { selectionPaths: [String], directoryPath: String, paneID: String, surface: "selection" | "tab" }
// `surface` says which menu invoked the command: for "tab"
// the subject is the tab's folder (directoryPath) and selectionPaths is empty.
// `ocelot.openInApp(bundleID, folder)` needs "app.open:<bundle id>"
// under "permissions" and opens FOLDERS of the context only: the current
// folder or a selected one. Tools spawned with `ocelot.spawn` run in the
// plugin's sandbox and cannot open other apps, so this is the way to do it.
function openInTerminal(folder) {
  if (!ocelot.openInApp("com.apple.Terminal", folder)) {
    ocelot.notify("Open in Terminal", "Terminal is not installed, or " + folder + " is not a folder.");
  }
}

ocelot.onCommand("openInTerminal.here", function (ctx) {
  // One selected folder opens itself; anything else opens the folder being shown.
  openInTerminal(ctx.selectionPaths.length === 1 ? ctx.selectionPaths[0] : ctx.directoryPath);
});

// Tab context menu contribution (manifest placement "tabMenu"): the tab's folder is the subject.
ocelot.onCommand("openInTerminal.tab", function (ctx) {
  openInTerminal(ctx.directoryPath);
});
