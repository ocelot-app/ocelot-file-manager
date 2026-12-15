#!/usr/bin/env -S python3 -I
"""Writes a language's translations into the String Catalogs.

  scripts/import-translations.py LANG TRANSLATIONS.json CATALOG...

TRANSLATIONS.json maps each English text to its translation: a string, or for
a key with one count an object of plural forms ({"one": …, "other": …}).
Entries land as "needs_review": a model draft until a speaker of the language
has read it (docs/LOCALIZATION.md). An entry someone already marked
"translated" is never overwritten. Keys are matched by their English text, so
InfoPlist keys (NSLocalNetworkUsageDescription) are found by their value.
"""

import json
import sys


def unit(value):
    return {"stringUnit": {"state": "needs_review", "value": value}}


def localization(value):
    if isinstance(value, dict):
        return {"variations": {"plural": {cat: unit(v) for cat, v in value.items()}}}
    return unit(value)


def reviewed(entry):
    """True when any form of this localization was marked translated by a person."""
    text = json.dumps(entry)
    return '"state": "translated"' in text or '"state" : "translated"' in text


def english(key, entry):
    en = entry.get("localizations", {}).get("en", {}).get("stringUnit", {})
    return en.get("value", key)


def main():
    lang, source, catalogs = sys.argv[1], sys.argv[2], sys.argv[3:]
    with open(source, encoding="utf-8") as f:
        translations = json.load(f)
    written = kept = missing = 0
    for path in catalogs:
        with open(path, encoding="utf-8") as f:
            catalog = json.load(f)
        for key, entry in catalog["strings"].items():
            if entry.get("shouldTranslate") is False or not key.strip():
                continue
            text = english(key, entry)
            if text not in translations:
                missing += 1
                continue
            locs = entry.setdefault("localizations", {})
            if lang in locs and reviewed(locs[lang]):
                kept += 1
                continue
            locs[lang] = localization(translations[text])
            written += 1
        with open(path, "w", encoding="utf-8") as f:
            # Sorted keys, as Xcode writes them, keep the diffs small.
            json.dump(catalog, f, ensure_ascii=False, indent=2, sort_keys=True)
            f.write("\n")
    print(f"{lang}: {written} written, {kept} kept (reviewed), {missing} without a translation")


main()
