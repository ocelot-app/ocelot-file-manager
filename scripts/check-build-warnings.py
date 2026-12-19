#!/usr/bin/env -S python3 -I
"""A build has no warnings, except those allowed on purpose.

  scripts/check-build-warnings.py LOG    LOG holds what xcodebuild printed

A compiler warning is allowed only where its line, or the line above it,
says why:   // warning-allowed: <the reason>
Swift has no comment that silences a warning, so this is the project's own
mark; the compiler still prints the warning, and this check lets it pass.
A warning of a build tool has no source line: it passes only when it matches
one of TOOL_WARNINGS below, each with its reason.

Prints each warning that is not allowed and exits 1.
"""
import re
import sys
from pathlib import Path

TAG = re.compile(r"//\s*warning-allowed:\s*\S")
# path:line:column: warning: text
COMPILER = re.compile(r"^(/[^:]+):(\d+):\d+: warning: (.*)$")
# Lowercase, as compilers and build tools write it; the capitalised
# "Warning:" lines are messages the app logs while the tests run.
ANY = re.compile(r"\bwarning: |^--- xcodebuild: WARNING: ")
# The snippet under a Swift diagnostic repeats it: "   |   `- warning: …".
SNIPPET = re.compile(r"^\s*\|")

TOOL_WARNINGS = [
    # Xcode runs its App Intents step for every target; the test bundles
    # declare no intents, and the step says so.
    re.compile(r"appintentsmetadataprocessor\[[0-9:]+\] warning: Metadata extraction skipped, "
               r"no AppIntents\.framework dependency found$"),
]


def tagged(path, number):
    """The warning's line or the one above it carries the mark."""
    try:
        lines = Path(path).read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        return False
    nearby = lines[max(number - 2, 0):number]
    return any(TAG.search(line) for line in nearby)


def findings(log):
    seen = set()
    for line in log.splitlines():
        if SNIPPET.match(line) or not ANY.search(line):
            continue
        compiler = COMPILER.match(line)
        if compiler:
            path, number, text = compiler.group(1), int(compiler.group(2)), compiler.group(3)
            if tagged(path, number):
                continue
            finding = f"{path}:{number}: warning: {text}"
        elif any(pattern.search(line) for pattern in TOOL_WARNINGS):
            continue
        else:
            finding = line.strip()
        # Each architecture compiles the file again and prints it again.
        if finding not in seen:
            seen.add(finding)
            yield finding


def main():
    if len(sys.argv) != 2:
        sys.exit("usage: scripts/check-build-warnings.py LOG")
    log = Path(sys.argv[1]).read_text(encoding="utf-8", errors="replace")
    found = list(findings(log))
    for finding in found:
        print(finding)
    if found:
        print(f"check-build-warnings: {len(found)} warning(s); fix them, or mark one that "
              "must stay with // warning-allowed: <reason> (CLAUDE.md, Definition of Done)")
        sys.exit(1)


if __name__ == "__main__":
    main()
