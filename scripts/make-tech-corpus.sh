#!/bin/bash
# Writes data/corpus/tech.txt: text typed on the English layout that must never be "corrected"
# into Russian (commands, options, identifiers). Sources: local man pages and this project's code.
# Used by i18n-eval as the false-correction check for technical text.
set -euo pipefail
cd "$(dirname "$0")/.."

OUT=data/corpus/tech.txt
mkdir -p "$(dirname "$OUT")"
: > "$OUT"

COMMANDS="ls cd cp mv rm mkdir rmdir ln chmod chown cat less head tail grep egrep find xargs sed awk sort uniq
cut tr wc tee diff patch tar gzip zip unzip curl ssh scp sftp rsync git make cc clang ld nm otool lipo
codesign security defaults launchctl plutil ps top kill killall pkill pgrep lsof netstat ifconfig ping
traceroute dig nslookup host route arp sudo su env export printf echo test date cal crontab at nohup
screen tmux vim vi nano emacs man apropos which whereis file stat du df mount umount diskutil hdiutil
dd md5 shasum openssl base64 hexdump od strings python3 perl ruby bash zsh sh ksh csh tcsh"

for command in $COMMANDS; do
    MANWIDTH=120 man "$command" 2>/dev/null | col -b >> "$OUT" || true
done
# Shell scripts only: the Swift sources hold wrong-layout test words ("ghbdtn") on purpose.
find scripts -name '*.sh' | sort | while read -r file; do
    cat "$file" >> "$OUT"
done
echo "$OUT: $(wc -w < "$OUT" | tr -d ' ') words"
