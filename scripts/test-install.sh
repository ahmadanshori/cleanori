#!/bin/bash
# Tests install.sh with a zip made by scripts/make-release.sh. Everything happens in a temporary folder: nothing in
# /Applications is touched and nothing is downloaded, except by the last test, which only runs with --online.
# Run from anywhere: scripts/test-install.sh [--online]
set -uo pipefail
cd "$(dirname "$0")/.."

zip=$(ls "$PWD"/build/release/Cleanori-*.zip 2>/dev/null | head -1)
[[ -n $zip ]] || { echo "run scripts/make-release.sh first" >&2; exit 1; }
work=$(mktemp -d)
work=$(cd "$work" && pwd -P)
app_pid=
trap '[[ -n $app_pid ]] && kill "$app_pid" 2>/dev/null; rm -rf "$work"' EXIT
failed=0

# check NAME CONDITION...: runs the condition and reports it.
check() {
    local name=$1; shift
    if "$@"; then echo "ok    $name"; else echo "FAIL  $name"; sed 's/^/      | /' "$work/out"; failed=1; fi
}
# install DIR ZIP: runs install.sh the way `curl … | bash` does, from standard input.
install() { CLEANORI_APP_DIR=$1 CLEANORI_ZIP=$2 bash <install.sh >"$work/out" 2>&1; }
said() { grep -q -- "$1" "$work/out"; }
signed() { codesign --verify --deep --strict "$1/Cleanori.app" 2>/dev/null; }
only_app() { [[ $(ls -A "$1") == Cleanori.app ]]; }
empty() { [[ -z $(ls -A "$1") ]]; }
not() { ! "$@"; }

mkdir "$work/new" "$work/bad" "$work/tampered" "$work/broken"
check "installs into an empty folder" install "$work/new" "$zip"
check "the installed app is signed" signed "$work/new"
check "leaves nothing else behind" only_app "$work/new"

touch "$work/new/Cleanori.app/old-version"
check "installs over an older version" install "$work/new" "$zip"
check "the older version is gone" test ! -e "$work/new/Cleanori.app/old-version"
check "leaves nothing else behind after an update" only_app "$work/new"

ditto -x -k "$zip" "$work/adhoc"
codesign --force --sign - "$work/adhoc/Cleanori.app" 2>/dev/null
ditto -c -k --keepParent "$work/adhoc/Cleanori.app" "$work/adhoc.zip"
check "refuses an app signed by someone else" not install "$work/bad" "$work/adhoc.zip"
check "says that the signature is wrong" said "signature"
check "installs nothing then" empty "$work/bad"
touch "$work/new/Cleanori.app/mine"
check "refuses it as an update too" not install "$work/new" "$work/adhoc.zip"
check "keeps the installed version then" test -e "$work/new/Cleanori.app/mine"
rm "$work/new/Cleanori.app/mine"

ditto -x -k "$zip" "$work/changed"
echo changed >>"$work/changed/Cleanori.app/Contents/Info.plist"
ditto -c -k --keepParent "$work/changed/Cleanori.app" "$work/changed.zip"
check "refuses an app that was changed after signing" not install "$work/tampered" "$work/changed.zip"
check "installs nothing then either" empty "$work/tampered"

head -c 100000 "$zip" >"$work/cut.zip"
check "refuses a download that was cut off" not install "$work/broken" "$work/cut.zip"
check "leaves nothing of it" empty "$work/broken"

check "refuses a folder that does not exist" not install "$work/nowhere" "$zip"
mkdir "$work/locked"; chmod 555 "$work/locked"
check "refuses a folder it may not write to" not install "$work/locked" "$zip"
check "names that folder" said "$work/locked"
chmod 755 "$work/locked"

# Stands in for an open Cleanori: a process with its path as its name.
(exec -a "$work/new/Cleanori.app/Contents/MacOS/Cleanori" sleep 60) &
app_pid=$!
sleep 1
check "refuses while that copy is open" not install "$work/new" "$zip"
check "asks to quit it" said "Quit Cleanori"
mkdir "$work/other"
check "a copy open elsewhere does not matter" install "$work/other" "$zip"
kill "$app_pid"; wait "$app_pid" 2>/dev/null; app_pid=

# A stand-in for mv that fails, or is stopped with ⌃C, when the new version is moved into place.
mkdir "$work/bin" "$work/swap"
ditto "$work/other/Cleanori.app" "$work/swap/Cleanori.app"
touch "$work/swap/Cleanori.app/mine"
for how in 'exit 1' 'kill -INT $PPID; sleep 1; exit 1'; do
    printf '#!/bin/bash\n[[ $1 != */new/Cleanori.app ]] || { %s; }\nexec /bin/mv "$@"\n' "$how" >"$work/bin/mv"
    chmod +x "$work/bin/mv"
    PATH=$work/bin:$PATH check "stops when the swap ends with: $how" not install "$work/swap" "$zip"
    check "puts the installed version back" test -e "$work/swap/Cleanori.app/mine"
    check "leaves nothing else behind then" only_app "$work/swap"
done

half=$(($(wc -c <install.sh) / 2))
mkdir "$work/half"
head -c "$half" install.sh | CLEANORI_APP_DIR=$work/half CLEANORI_ZIP=$zip bash >"$work/out" 2>&1
check "half a script does nothing" empty "$work/half"

if [[ ${1:-} == --online ]]; then
    mkdir "$work/online"
    CLEANORI_APP_DIR=$work/online bash <install.sh >"$work/out" 2>&1
    check "installs the latest release from GitHub" signed "$work/online"
    cat "$work/out"
fi

[[ $failed == 0 ]] && echo "all passed"
exit "$failed"
