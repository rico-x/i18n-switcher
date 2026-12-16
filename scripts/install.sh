#!/bin/bash
# Builds i18n-switcher, installs it into /Applications (DEST=… for another folder) and starts it.
# The running copy is stopped first. Build options as in build-app.sh (SIGN_IDENTITY, UNIVERSAL).
set -euo pipefail
cd "$(dirname "$0")/.."

DEST=${DEST:-/Applications}
PATTERN='i18n-switcher.app/Contents/MacOS/i18n-switcher'

./scripts/build-app.sh
if pgrep -f "$PATTERN" >/dev/null; then
    pkill -f "$PATTERN" || true
    sleep 0.5
fi
rm -rf "$DEST/i18n-switcher.app"
ditto build/i18n-switcher.app "$DEST/i18n-switcher.app"
open "$DEST/i18n-switcher.app"
echo "Installed $DEST/i18n-switcher.app"
