#!/bin/bash
# Renders Resources/AppIcon.icns with the app's own drawing code (Sources/I18NSwitcher/Flags.swift):
# a rounded square split along the diagonal, US flag upper left, Russian flag lower right.
# Rerun after changing Flags.swift; build-app.sh only copies the result.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product i18n-switcher
BIN_DIR=$(swift build -c release --show-bin-path)
WORK=$(mktemp -d -t i18n-icon)
trap 'rm -rf "$WORK"' EXIT

"$BIN_DIR/i18n-switcher" --make-icon "$WORK/AppIcon.iconset"
iconutil -c icns -o Resources/AppIcon.icns "$WORK/AppIcon.iconset"
echo "Resources/AppIcon.icns: $(wc -c < Resources/AppIcon.icns | tr -d ' ') bytes"
