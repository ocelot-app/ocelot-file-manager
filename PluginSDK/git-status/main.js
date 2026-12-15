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

ocelot.provideColumn("gitstatus.state", function (paths, ctx) {
  var top = ocelot.spawn("git", ["rev-parse", "--show-toplevel"], ctx.directoryPath);
  if (top.status !== 0) return {};                       // not a repository → all empty
  var root = top.stdout.trim();
  // --no-optional-locks: a status never rewrites the index it is reading
  // (that write would itself look like a change to the index).
  var status = ocelot.spawn("git", ["--no-optional-locks", "status", "--porcelain", "--untracked-files=all", "--ignored=no", "--", "."], ctx.directoryPath);
  if (status.status !== 0) return {};
  var marks = {};                                         // absolute path → code
  status.stdout.split("\n").forEach(function (line) {
    if (line.length < 4) return;
    var code = codeFor(line.substring(0, 2));
    if (!code) return;
    var rel = line.substring(3);
    var arrow = rel.indexOf(" -> ");
    if (arrow >= 0) rel = rel.substring(arrow + 4);
    if (rel.charAt(0) === '"') rel = rel.substring(1, rel.length - 1);
    var abs = root + "/" + rel;
    // Mark the entry and every ancestor folder with the highest-priority code.
    var parts = abs.split("/");
    for (var i = parts.length; i > 1; i--) {
      var p = parts.slice(0, i).join("/");
      if (p === root) break;
      if (!marks[p] || PRIORITY.indexOf(code) < PRIORITY.indexOf(marks[p])) marks[p] = code;
    }
  });
  var out = {};
  paths.forEach(function (path) {
    var code = marks[path];
    out[path] = code ? BADGES[code] : null;
  });
  return out;
});

ocelot.onCommand("gitstatus.refresh", function () {
  ocelot.invalidateColumn("gitstatus.state");
});
