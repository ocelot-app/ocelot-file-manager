#!/usr/bin/env -S python3 -I
"""Lists where a language's translations differ from the words macOS itself uses.

  scripts/compare-apple-terms.py LANG CATALOG...

Reads Finder's and AppKit's own translations from this Mac (read only) and,
for every catalog key whose English text is also a Finder or AppKit string,
prints our translation next to Apple's when they differ. A list to judge, not
a failure: one English key can mean two things here ("Kind" of a file and of
a server) or Apple's word can belong to another context (a sort menu's
"by Name"), so keep a difference when it reads better in our place.
"""

import collections
import glob
import json
import os
import plistlib
import sys

ROOTS = [
    "/System/Library/CoreServices/Finder.app/Contents/Resources",
    "/System/Library/Frameworks/AppKit.framework/Resources",
]
# Catalog codes whose .lproj folder has another name.
LPROJ = {"zh-Hans": "zh_CN", "zh-Hant": "zh_TW", "pt-BR": "pt_BR", "es-419": "es_419", "nb": "no"}


def strings(folder):
    """(table, key) -> text for every .strings file in an .lproj folder."""
    found = {}
    for path in glob.glob(os.path.join(folder, "*.strings")):
        try:
            with open(path, "rb") as f:
                data = plistlib.load(f)
        except Exception:  # a text-format or damaged table: not needed
            continue
        if isinstance(data, dict):
            for key, text in data.items():
                if isinstance(text, str):
                    found[(os.path.basename(path), key)] = text
    return found


def apple_terms(lang):
    """English text -> Apple's most frequent translation of it."""
    votes = collections.defaultdict(collections.Counter)
    for root in ROOTS:
        english = strings(os.path.join(root, "en.lproj"))
        local = strings(os.path.join(root, LPROJ.get(lang, lang) + ".lproj"))
        for key, text in english.items():
            if key in local:
                votes[text][local[key]] += 1
    return {text: counter.most_common(1)[0][0] for text, counter in votes.items()}


def ours(entry, lang):
    unit = entry.get("localizations", {}).get(lang, {}).get("stringUnit", {})
    return unit.get("value")


def main():
    lang, catalogs = sys.argv[1], sys.argv[2:]
    apple = apple_terms(lang)
    if not apple:
        sys.exit(f"compare-apple-terms: macOS has no {lang} translation here")
    for path in catalogs:
        with open(path, encoding="utf-8") as f:
            entries = json.load(f)["strings"]
        for key in sorted(entries):
            mine, theirs = ours(entries[key], lang), apple.get(key)
            # Apple writes a no-break space where we write a plain one.
            if mine and theirs and mine != theirs.replace(" ", " "):
                print(f"{lang}: {key!r}: ours {mine!r}, macOS {theirs!r}")


main()
