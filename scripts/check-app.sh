#!/bin/bash
# Checks a built bundle: Info.plist, date version, signature, dictionaries and license files.
#   scripts/check-app.sh [APP]            default build/i18n-switcher.app
#   ARCHS="arm64 x86_64" scripts/check-app.sh APP   also requires these architectures
set -euo pipefail
APP=${1:-build/i18n-switcher.app}
fail() { echo "check-app: $APP: $*" >&2; exit 1; }

[[ -d "$APP" ]] || fail "no such bundle"
plutil -lint -s "$APP/Contents/Info.plist" || fail "Info.plist does not parse"
version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
pattern='^[0-9]{4}\.[1-9][0-9]?\.[1-9][0-9]?(\.[0-9]+)?$'
[[ $version =~ $pattern ]] || fail "version \"$version\" is not a date YYYY.M.D"
commit=$(/usr/libexec/PlistBuddy -c "Print :I18NCommit" "$APP/Contents/Info.plist" 2>/dev/null) || fail "no I18NCommit"
[[ $commit =~ ^[0-9a-f]{7,}\+?$|^unknown$ ]] || fail "I18NCommit \"$commit\" is not a commit"
codesign --verify --strict "$APP" || fail "signature does not verify"
for file in Contents/Resources/LICENSE Contents/Resources/dict/NOTICE.md \
            Contents/Resources/dict/en.i18nd Contents/Resources/dict/ru.i18nd; do
    [[ -s "$APP/$file" ]] || fail "missing $file"
done
archs=$(lipo -archs "$APP/Contents/MacOS/i18n-switcher")
for arch in ${ARCHS:-}; do
    [[ " $archs " == *" $arch "* ]] || fail "no $arch slice (has: $archs)"
done
echo "check-app: $APP OK ($version, $commit, $archs)"
