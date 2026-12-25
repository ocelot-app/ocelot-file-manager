// Git Status column + icon badges. ONE `git status` per batch, never per file.
// The badges follow `git add` / commit by themselves: the manifest names
// `.git/index` in `refreshWhenChanged`, so the host drops the cached badges
// when the repository's index changes. "Refresh Git Status"
// in the Plugins menu does the same by hand (`ocelot.invalidateColumn`, 1.6).
var BADGES = {
  "M": { symbol: "pencil.circle.fill", color: "orange" },
  "A": { symbol: "plus.circle.fill", color: "green" },
  "D": { symbol: "minus.circle.fill", color: "red" },
  "R": { symbol: "arrow.right.circle.fill", color: "orange" },
  "C": { symbol: "doc.on.doc.fill", color: "orange" },
  "U": { symbol: "exclamationmark.triangle.fill", color: "red" },
  "?": { symbol: "questionmark.circle.fill", color: "gray" },
  "!": { symbol: "eye.slash.circle.fill", color: "gray" }
};
var PRIORITY = ["U", "M", "A", "D", "R", "C", "?", "!"];

function codeFor(xy) {
  // porcelain: X = index, Y = worktree. Pick the most important of the two.
  var x = xy.charAt(0), y = xy.charAt(1);
  if (x === "?" || y === "?") return "?";
  if (x === "!" || y === "!") return "!";
  var best = null;
  [x, y].forEach(function (c) {
    if (c === " " || c === ".") return;
    if (best === null || PRIORITY.indexOf(c) < PRIORITY.indexOf(best)) best = c;
  });
  return best;
}

// One spelling for a path: "й" may be one character or a letter with a sign
// over it, and git does not always answer with the form the disk has.
function key(path) { return path.normalize("NFC"); }

ocelot.provideColumn("gitstatus.state", function (paths, ctx) {
  // Where the folder is inside the repository: "" for its root, else "sub/deep/".
  // Paths are built from the folder as it is shown: git names the root by its
  // real path, which differs when the folder is reached through a symbolic link.
  var inside = ocelot.spawn("git", ["rev-parse", "--show-prefix"], ctx.directoryPath);
  if (inside.status !== 0) return {};                    // not a repository → all empty
  var prefix = key(inside.stdout.replace(/\n$/, ""));
  var folder = key(ctx.directoryPath);
  // --no-optional-locks: a status never rewrites the index it is reading
  // (that write would itself look like a change to the index).
  // core.fsmonitor=false: a repository's settings can name a program for git to
  // run here; opening a folder somebody else prepared must not start it.
  // -z: names come as they are; without it git escapes every letter outside ASCII.
  var status = ocelot.spawn("git", ["--no-optional-locks", "-c", "core.fsmonitor=false", "status", "--porcelain", "-z", "--untracked-files=all", "--ignored=no", "--", "."], ctx.directoryPath);
  if (status.status !== 0) return {};
  var marks = {};                                         // key(absolute path) → code
  var entries = status.stdout.split("\0");                // "XY name", …
  for (var e = 0; e < entries.length; e++) {
    var entry = entries[e];
    if (entry.length < 4) continue;
    var xy = entry.substring(0, 2);
    if (/[RC]/.test(xy)) e++;                             // the old name follows: not an entry
    var code = codeFor(xy);
    if (!code) continue;
    var rel = key(entry.substring(3));
    if (rel.indexOf(prefix) !== 0) continue;              // outside the folder shown
    // Mark the entry and every folder above it with the highest-priority code.
    var parts = rel.substring(prefix.length).split("/");
    for (var i = parts.length; i > 0; i--) {
      var p = folder + "/" + parts.slice(0, i).join("/");
      if (!marks[p] || PRIORITY.indexOf(code) < PRIORITY.indexOf(marks[p])) marks[p] = code;
    }
  }
  var out = {};
  paths.forEach(function (path) {
    var code = marks[key(path)];
    out[path] = code ? BADGES[code] : null;
  });
  return out;
});

ocelot.onCommand("gitstatus.refresh", function () {
  ocelot.invalidateColumn("gitstatus.state");
});
