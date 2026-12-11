#!/bin/bash
# Resolves the pinned ktlint release for lint-checking generated Kotlin. Prints one line: the path
# of a runnable ktlint. Downloads it once into a cache and checks its SHA-256. Exits non-zero (with
# nothing on stdout) when it is unavailable, so callers can treat that as "skip this check".
set -euo pipefail

VERSION="1.5.0"
SHA256="a16be01dcc480aab2f55f444b620142152f66e31564b3b9376506d624c28a2ad"
CACHE_DIR="${TMPDIR:-/tmp}/amoo-ktlint/$VERSION"
BINARY="$CACHE_DIR/ktlint"

command -v java >/dev/null 2>&1 || exit 1

if [ ! -x "$BINARY" ]; then
    mkdir -p "$CACHE_DIR"
    download="$CACHE_DIR/ktlint.download"
    curl -sSfL -o "$download" "https://github.com/pinterest/ktlint/releases/download/$VERSION/ktlint" || exit 1
    actual=$(shasum -a 256 "$download" | cut -d' ' -f1)
    if [ "$actual" != "$SHA256" ]; then
        rm -f "$download"
        exit 1
    fi
    chmod +x "$download"
    mv "$download" "$BINARY"
fi
echo "$BINARY"
