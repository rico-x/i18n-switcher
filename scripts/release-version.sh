#!/bin/bash
# Release versions are the UTC date: YYYY.M.D, and YYYY.M.D.N for the N-th release of one day.
#   scripts/release-version.sh          the next free version for today (by the local git tags)
#   scripts/release-version.sh vVER     checks a tag or a version: a real date, not after today
#                                       (UTC); prints the version without the "v"
set -euo pipefail
cd "$(dirname "$0")/.."

# "Y.M.D" when Y-M-D is a calendar date, nothing otherwise. BSD date (macOS) or GNU date (Linux).
calendar_date() {
    if date -u -j -f %Y-%m-%d 2000-01-01 +%Y >/dev/null 2>&1; then
        date -u -j -f %Y-%m-%d "$1" +%Y.%-m.%-d 2>/dev/null || true
    else
        date -u -d "$1" +%Y.%-m.%-d 2>/dev/null || true
    fi
}

today=$(date -u +%Y.%-m.%-d)

if [[ $# -eq 0 ]]; then
    version=$today
    n=1
    while git rev-parse -q --verify "refs/tags/v$version" >/dev/null 2>&1; do
        n=$((n + 1))
        version=$today.$n
    done
    echo "$version"
    exit 0
fi

version=${1#v}
pattern='^([0-9]{4})\.([1-9][0-9]?)\.([1-9][0-9]?)(\.([2-9]|[1-9][0-9]+))?$'
if [[ ! $version =~ $pattern ]]; then
    echo "release-version: $1 is not vYYYY.M.D or vYYYY.M.D.N (UTC date, no leading zeros)" >&2
    exit 1
fi
year=${BASH_REMATCH[1]} month=${BASH_REMATCH[2]} day=${BASH_REMATCH[3]}
if [[ "$(calendar_date "$year-$month-$day")" != "$year.$month.$day" ]]; then
    echo "release-version: $1: there is no such date" >&2
    exit 1
fi
if (( year * 10000 + month * 100 + day > $(date -u +%Y%m%d) )); then
    echo "release-version: $1 is later than today, $today UTC" >&2
    exit 1
fi
echo "$version"
