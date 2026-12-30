#!/bin/bash
# Removes the app. The saved records stay in ~/Library/Application Support/Moorenest.
set -euo pipefail
cd "$(dirname "$0")"
source ./installed-app.sh
stop_app
rm -rf "$DEST"
echo "Removed. Also check System Settings > General > Login Items."
