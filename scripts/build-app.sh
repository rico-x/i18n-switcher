#!/bin/bash
# Builds build/i18n-switcher.app.
#   REVIEW=1         Separate output in build/review without replacing the normal bundles
#   SANDBOX=1        App Sandbox build in build/sandbox/i18n-switcher.app (same bundle id, so
#                    the Accessibility permission is shared; settings live in its container)
#   UNIVERSAL=1      arm64 + x86_64 (default: this Mac's architecture)
#   VERSION=…        CFBundleShortVersionString. Default: today's UTC date, YYYY.M.D
#                    (releases take it from the tag, see scripts/release-version.sh)
#   SIGN_IDENTITY=…  codesign identity. Default: the local certificate
#                    "i18n-switcher Local Signing" if it is in the keychain (its
#                    hash pins the designated requirement, so the Accessibility
#                    permission survives rebuilds), otherwise ad-hoc "-".
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=${VERSION:-$(date -u +%Y.%-m.%-d)}
BUILD=$(date -u +%Y%m%d%H%M)
# Commit shown in the menu; "+" marks uncommitted changes in tracked files.
COMMIT=$(git rev-parse --short HEAD 2>/dev/null || echo unknown)
if [[ "$COMMIT" != unknown ]] && ! git diff --quiet HEAD 2>/dev/null; then
    COMMIT="$COMMIT+"
fi
APP=build/i18n-switcher.app
ENTITLEMENTS=()
if [[ "${SANDBOX:-0}" == 1 ]]; then
    APP=build/sandbox/i18n-switcher.app
    ENTITLEMENTS=(--entitlements Resources/sandbox.entitlements)
fi
if [[ "${REVIEW:-0}" == 1 ]]; then
    APP="build/review/${APP#build/}"
fi
ARCH_FLAGS=()
if [[ "${UNIVERSAL:-0}" == 1 ]]; then
    ARCH_FLAGS=(--arch arm64 --arch x86_64)
fi

swift build -c release --product i18n-switcher ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"}
BIN_DIR=$(swift build -c release --show-bin-path ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"})

rm -rf "$APP"
mkdir -p "$(dirname "$APP")"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/i18n-switcher" "$APP/Contents/MacOS/i18n-switcher"
# Icon rendered by scripts/make-icon.sh.
if [[ -f Resources/AppIcon.icns ]]; then
    cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
else
    echo "warning: no Resources/AppIcon.icns (./scripts/make-icon.sh), the app has no icon" >&2
fi
# Dictionaries built by i18n-dict; without them the app falls back to the small built-in lists.
if ls Resources/dict/*.i18nd >/dev/null 2>&1; then
    mkdir -p "$APP/Contents/Resources/dict"
    cp Resources/dict/*.i18nd Resources/dict/NOTICE.md "$APP/Contents/Resources/dict/"
else
    echo "warning: no Resources/dict/*.i18nd (swift run -c release i18n-dict), using built-in word lists" >&2
fi
cp LICENSE "$APP/Contents/Resources/LICENSE"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" -e "s/__COMMIT__/$COMMIT/" Resources/Info.plist > "$APP/Contents/Info.plist"

LOCAL_IDENTITY="i18n-switcher Local Signing"
if [[ -z "${SIGN_IDENTITY:-}" ]]; then
    if security find-certificate -c "$LOCAL_IDENTITY" >/dev/null 2>&1; then
        SIGN_IDENTITY=$LOCAL_IDENTITY
    else
        SIGN_IDENTITY=-
        echo "warning: no \"$LOCAL_IDENTITY\" certificate, signing ad-hoc" >&2
    fi
fi

if [[ "$SIGN_IDENTITY" == "$LOCAL_IDENTITY" ]]; then
    # tccd keeps the designated requirement only for a trusted signer; for an untrusted one
    # it pins the cdhash and the Accessibility permission dies with the next rebuild.
    cert=$(mktemp -t i18n-cert)
    security find-certificate -c "$LOCAL_IDENTITY" -p > "$cert"
    if ! security verify-cert -c "$cert" -p codeSign >/dev/null 2>&1; then
        echo "warning: \"$LOCAL_IDENTITY\" is not trusted for code signing, so macOS ties the" >&2
        echo "         Accessibility permission to this exact build. Trust it once (asks for your password):" >&2
        echo "         security add-trusted-cert -r trustRoot -p codeSign -k ~/Library/Keychains/login.keychain-db $cert" >&2
    else
        rm -f "$cert"
    fi
fi

codesign --force --options runtime ${ENTITLEMENTS[@]+"${ENTITLEMENTS[@]}"} --sign "$SIGN_IDENTITY" "$APP"
codesign --verify --strict "$APP"
echo "Built $APP ($VERSION, $BUILD, $COMMIT), signed with $SIGN_IDENTITY"
codesign -d -r- "$APP" 2>&1 | grep designated
