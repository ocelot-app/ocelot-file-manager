#!/usr/bin/env -S python3 -I
"""Links in the documents: every relative link points at a file in the tree,
and none at a document outside the checked set.

  scripts/check-docs.py    every Markdown document (make lint, CI);
                           LINT_DOCUMENTS=FILE narrows the set to the paths
                           FILE lists, one per line

Prints file:line: finding and exits 1.
"""
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
# [text](target) or [text](target "title")
LINK = re.compile(r'\]\(([^)\s]+)(?:\s+"[^"]*")?\)')
SCHEME = re.compile(r"^[a-z][a-z0-9+.-]*:", re.I)
FENCE = re.compile(r"^\s*```")


def documents():
    listed = os.environ.get("LINT_DOCUMENTS")
    if listed:
        paths = Path(listed).read_text(encoding="utf-8").splitlines()
    else:
        listing = subprocess.run(
            ["git", "-c", "core.quotePath=false", "ls-files",
             "--cached", "--others", "--exclude-standard", "--", "*.md"],
            cwd=ROOT, capture_output=True, text=True, check=True,
        )
        paths = listing.stdout.splitlines()
    return sorted(path for path in paths if (ROOT / path).is_file())


def normalized(path):
    """'docs/user/../README.md' → 'docs/README.md'"""
    parts = []
    for part in path.split("/"):
        if part in ("", "."):
            continue
        if part == "..":
            if parts:
                parts.pop()
            continue
        parts.append(part)
    return "/".join(parts)


def findings(document, checked):
    folder = document.rpartition("/")[0]
    in_fence = False
    text = (ROOT / document).read_text(encoding="utf-8", errors="replace")
    for number, line in enumerate(text.split("\n"), start=1):
        if FENCE.match(line):
            in_fence = not in_fence
            continue
        if in_fence:
            continue
        for target in LINK.findall(line):
            if SCHEME.match(target) or target.startswith("#"):  # a URL, or an anchor on this page
                continue
            file = target.partition("#")[0]
            if not file:
                continue
            path = normalized(f"{folder}/{file}" if folder else file)
            if not (ROOT / path).exists():
                yield f"{document}:{number}: link to a missing file: {target}"
            elif path.endswith(".md") and path not in checked:
                yield f"{document}:{number}: link to a document outside the checked set: {target}"


def main():
    checked = documents()
    known = set(checked)
    found = [finding for document in checked for finding in findings(document, known)]
    for line in found:
        print(line)
    if found:
        print(f"check-docs: {len(found)} finding(s) in the documents")
        sys.exit(1)


if __name__ == "__main__":
    main()
