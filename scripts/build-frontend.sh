#!/usr/bin/env bash
# Build the Dhira frontend by copying source files to dist/
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
SRC_DIR="$ROOT_DIR/apps/dhira-web/src"
DIST_DIR="$ROOT_DIR/apps/dhira-web/dist"

echo "Building Dhira frontend..."

mkdir -p "$DIST_DIR"

cp "$SRC_DIR/index.html" "$DIST_DIR/"
cp "$SRC_DIR/style.css" "$DIST_DIR/"
cp "$SRC_DIR/app.js" "$DIST_DIR/"

echo "Frontend built at $DIST_DIR"
ls -la "$DIST_DIR/"
