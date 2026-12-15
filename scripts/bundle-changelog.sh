#!/bin/bash
# Build phase of the app: copies the changelog into the bundle as
# CHANGELOG.md, where What's New reads it.
#   scripts/bundle-changelog.sh NAME    a file at the root of the tree
# `make gen` writes the name into the project (OCELOT_CHANGELOG in the
# Makefile). No name, or no such file, stops the build: a project generated
# another way does not know which changelog is the readers'.
set -euo pipefail

name="${1:-}"
if [ -z "$name" ]; then
  echo "error: the project names no changelog; generate it with make gen" >&2
  exit 1
fi
changelog="$SRCROOT/$name"
if [ ! -f "$changelog" ]; then
  echo "error: no changelog at $changelog" >&2
  exit 1
fi

target="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
mkdir -p "$target"
cp "$changelog" "$target/CHANGELOG.md"
