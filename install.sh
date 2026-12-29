#!/bin/bash
# Installs Cleanori, or updates it to the latest release:
#
#   curl -fsSL https://raw.githubusercontent.com/ahmadanshori/cleanori/main/install.sh | bash
#
# It downloads the release from GitHub, checks that it carries Cleanori's own signature and has not been changed since,
# and puts it in /Applications. If anything is wrong it stops, and an installed copy stays as it was.
#
#   CLEANORI_APP_DIR   another folder to install in, such as ~/Applications
#   CLEANORI_ZIP       a zip on this Mac to install instead of the latest release (its signature is checked too)
set -euo pipefail

repo=https://github.com/ahmadanshori/cleanori
# The certificate every release is signed with. macOS ties Full Disk Access to it as well, so updates keep the permission.
requirement='identifier "dev.ori.Cleanori" and certificate leaf = H"dad9684aa7c0f5fe9216a1c7bc42320e769a2dcb"'
staging=
app=

# Whatever happens, even ⌃C: the installed copy goes back if no new one took its place, and nothing else stays behind.
clean_up() {
    [[ ! -e $staging/old || -e $app ]] || mv "$staging/old" "$app"
    rm -rf "$staging"
}

fail() {
    echo "Cleanori was not installed: $1" >&2
    exit 1
}

is_open() {
    local newline=$'\n'
    [[ $newline$(ps -axww -o command=) == *"$newline$1/Contents/MacOS/"* ]]
}

# Everything is in a function that the last line calls, so that a script cut off while downloading does nothing.
main() {
    local dir=${CLEANORI_APP_DIR:-/Applications} zip=${CLEANORI_ZIP:-} release version
    app=$dir/Cleanori.app

    [[ $(uname) == Darwin ]] || fail "it is a macOS app."
    version=$(sw_vers -productVersion)
    [[ ${version%%.*} -ge 15 ]] || fail "it needs macOS 15 or later, and this Mac has $version."
    [[ $(id -u) != 0 ]] || fail "run this without sudo, so that the app belongs to you."
    [[ -d $dir ]] || fail "there is no folder $dir."
    [[ -w $dir ]] || fail "you may not write to $dir. Use an administrator account, or set CLEANORI_APP_DIR to a folder of your own."
    ! is_open "$app" || fail "it is open. Quit Cleanori (⌘Q) and run this again."

    # In the same folder, so that the new version takes the old one's place in one step.
    staging=$(mktemp -d "$dir/.cleanori-install.XXXXXX")
    trap clean_up EXIT

    if [[ -z $zip ]]; then
        release=$(curl -fsSLI -o /dev/null -w '%{url_effective}' "$repo/releases/latest") || fail "GitHub cannot be reached."
        release=${release##*/}
        [[ $release == v[0-9]* ]] || fail "no release was found at $repo/releases."
        echo "Downloading Cleanori ${release#v}…"
        zip=$staging/Cleanori.zip
        curl -fL --progress-bar -o "$zip" "$repo/releases/download/$release/Cleanori-${release#v}.zip" ||
            fail "the download failed."
    fi

    ditto -x -k "$zip" "$staging/new" 2>/dev/null || fail "the download is incomplete. Run this again."
    codesign --verify --deep --strict -R="$requirement" "$staging/new/Cleanori.app" 2>/dev/null ||
        fail "the download does not carry Cleanori's signature."

    if [[ -e $app ]]; then
        mv "$app" "$staging/old" || fail "the installed copy in $dir cannot be replaced. Move it to the Trash and run this again."
    fi
    mv "$staging/new/Cleanori.app" "$app" || fail "it cannot be moved to $dir."

    version=$(defaults read "$app/Contents/Info" CFBundleShortVersionString)
    echo "Cleanori $version is in $dir."
    echo "The first time, open its Settings (⌘,) and give it Full Disk Access. Updates keep it."
}

main
