#!/bin/bash
# End-to-end self-test: stops the running instance, starts a test instance that types into
# its own window through the real event tap, prints the report and restarts the app.
#   SANDBOX=1  test the App Sandbox build (build/sandbox); the main build is restarted after.
set -euo pipefail
cd "$(dirname "$0")/.."

OUTPUT=build
if [[ "${REVIEW:-0}" == 1 ]]; then OUTPUT=build/review; fi
MAIN_APP="$OUTPUT/i18n-switcher.app"
APP=$MAIN_APP
PATTERN='i18n-switcher.app/Contents/MacOS/i18n-switcher'
REPORT="$HOME/Library/Logs/i18n-switcher/selftest.txt"
if [[ "${SANDBOX:-0}" == 1 ]]; then
    APP="$OUTPUT/sandbox/i18n-switcher.app"
    # A sandboxed app's home is its container.
    REPORT="$HOME/Library/Containers/local.i18n-switcher/Data/Library/Logs/i18n-switcher/selftest.txt"
fi

[[ -d "$APP" ]] || SANDBOX=${SANDBOX:-0} ./scripts/build-app.sh

# The copy that was running (/Applications or build) is the one started again.
running_app=""
if pid=$(pgrep -f "$PATTERN" | head -1) && [[ -n "$pid" ]]; then
    running_app=$(ps -o comm= -p "$pid")
    running_app=${running_app%/Contents/MacOS/*}
    [[ -d "$running_app" ]] || running_app=$MAIN_APP
    pkill -f "$PATTERN"
    sleep 0.5
fi

rm -f "$REPORT"
echo "Самопроверка идёт около двух с половиной минут: не трогайте клавиатуру и мышь, пока не появится строка ИТОГ." >&2
open -n -W "$APP" --args --self-test || true

if [[ -f "$REPORT" ]]; then cat "$REPORT"; echo; else echo "Отчёт не создан"; fi
if [[ -n "$running_app" ]]; then sleep 1; open "$running_app"; fi
grep -q '^ИТОГ: OK' "$REPORT" 2>/dev/null
