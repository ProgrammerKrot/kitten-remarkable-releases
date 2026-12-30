#!/bin/sh
# kc-update.sh check|apply|rollback - update KittyCat and Send to Kitten from GitHub releases, over Wi-Fi.
#
# A release has three files: latest.txt (key=value: version, build, package, size, sha256, notes),
# latest.sig (ECDSA signature of latest.txt) and the package. Nothing is installed unless the signature
# matches update.pub, which came with the version already on the tablet, and the build number is newer.
# The replaced files are kept in update/prev; they come back if the new version does not start.
#
# Progress is in update/status (state=, msg=); KittyCat > Update shows it.
# Tests: KC_ROOT = another root folder (nothing is restarted), KC_SRC = folder with the release files.

ROOT=${KC_ROOT:-/home/root}
REPO=https://github.com/ProgrammerKrot/kitten-remarkable-releases/releases
KC=$ROOT/kittycat
U=$KC/update
W=$U/work
CR=$(printf '\r')
umask 022
mkdir -p "$U"

status() { # state message
    printf 'state=%s\nmsg=%s\n' "$1" "$2" > "$U/status.new" && mv -f "$U/status.new" "$U/status"
    echo "$1: $2"
}
fail() { status failed "$1"; exit 1; }
field() { sed -n "s/^$1=//p" "$2" 2>/dev/null | sed -n 1p; }

fetch() { # "latest/download/x" or "download/vN/x", destination
    if [ -n "${KC_SRC:-}" ]; then cp "$KC_SRC/$(basename "$1")" "$2"; return; fi
    url=$REPO/$1
    for hop in 1 2 3 4 5; do
        rest=${url#https://}; host=${rest%%/*}; path=/${rest#*/}
        case $url in https://*) ;; *) return 1;; esac
        case $host in github.com|*.githubusercontent.com) ;; *) return 1;; esac
        printf 'GET %s HTTP/1.0\r\nHost: %s\r\nUser-Agent: kc-update\r\nAccept: */*\r\nConnection: close\r\n\r\n' "$path" "$host" |
            timeout 120 openssl s_client -quiet -verify_return_error -verify_hostname "$host" \
                -connect "$host:443" -servername "$host" > "$2.raw" 2>/dev/null
        loc=""; code=""
        # read takes one byte at a time, so cat gets the body untouched
        { IFS= read -r line; code=$(printf '%s' "$line" | cut -d' ' -f2)
          while IFS= read -r line; do
              line=${line%"$CR"}; [ -n "$line" ] || break
              case $line in [Ll]ocation:*) loc=${line#*: };; esac
          done
          cat > "$2"; } < "$2.raw"
        case $code in
            200) return 0;;
            301|302|303|307|308) [ -n "$loc" ] || return 1; url=$loc;;
            *) return 1;;
        esac
    done
    return 1
}

check() { # leaves the verified manifest in update/latest.txt
    rm -rf "${KC:?}/update/work"; mkdir -p "$W"
    status checking "Checking for updates..."
    fetch latest/download/latest.txt "$W/latest.txt" && fetch latest/download/latest.sig "$W/latest.sig" ||
        fail "Cannot reach the releases on GitHub. Is Wi-Fi on?"
    openssl dgst -sha256 -verify "$KC/update.pub" -signature "$W/latest.sig" "$W/latest.txt" >/dev/null 2>&1 ||
        fail "The release is not signed with our key; nothing was changed"
    version=$(field version "$W/latest.txt"); build=$(field build "$W/latest.txt"); package=$(field package "$W/latest.txt")
    case $version in ""|*[!0-9A-Za-z.]*) fail "Bad version in the release";; esac
    case $build in ""|*[!0-9]*) fail "Bad build number in the release";; esac
    case $package in ""|.*|*[!0-9A-Za-z._-]*) fail "Bad package name in the release";; esac
    mv -f "$W/latest.txt" "$U/latest.txt"
    current=$(field build "$KC/VERSION"); current=${current:-0}
    if [ "$build" -gt "$current" ]; then status available "Version $version is available"
    else status current "This is the latest version"; fi
}

copy_in() { # source-dir list ; each file is replaced in one step, a running script keeps its old copy
    while IFS= read -r f; do
        mkdir -p "$(dirname "$ROOT/$f")" && cp -p "$1/$f" "$ROOT/$f.kcnew" && mv -f "$ROOT/$f.kcnew" "$ROOT/$f" || return 1
    done < "$2"
}

activate() { # restart only what is needed ; $1 = ui if the reMarkable UI has to restart
    [ -z "${KC_ROOT:-}" ] || return 0
    "$KC/kc-start.sh" >/dev/null 2>&1
    systemctl is-active --quiet kitten-poll && "$ROOT/kitten-poll.sh" start >/dev/null 2>&1
    [ "$1" = ui ] && bash "$ROOT/xovi/start" >/dev/null 2>&1
    return 0
}

healthy() { # $1 as in activate
    [ -z "${KC_ROOT:-}" ] || return "${KC_TEST_HEALTH:-0}"
    if [ "$1" = ui ]; then
        sleep 5; before=$(pidof xochitl); sleep 20
        [ -n "$before" ] && [ "$(pidof xochitl)" = "$before" ] && grep -q xovi.so "/proc/$before/maps" || return 1
    fi
    for try in 1 2 3; do
        wget -q -T 5 -O - http://127.0.0.1:8750/status 2>/dev/null | grep -q '"os"' && return 0
        sleep 2
    done
    return 1
}

restore() {
    [ -f "$U/prev/list" ] || return 1
    copy_in "$U/prev/files" "$U/prev/list" || return 1
    # files that the update added
    while IFS= read -r f; do rm -f "${ROOT:?}/${f:?}"; done < "$U/prev/added"
    rm -f "${KC:?}/update/installing"
    activate "$(cat "$U/prev/restart")"
}

apply() {
    # an update cut short, for example by an empty battery, leaves this mark
    [ ! -f "$U/installing" ] || restore || fail "Cannot undo the interrupted update"
    check
    [ "$build" -gt "$current" ] || return 0
    status downloading "Downloading $version..."
    fetch "download/v$version/$package" "$W/package" || fail "Download failed, nothing was changed"
    [ "$(wc -c < "$W/package" | tr -d ' ')" = "$(field size "$U/latest.txt")" ] &&
        [ "$(sha256sum "$W/package" | cut -d' ' -f1)" = "$(field sha256 "$U/latest.txt")" ] ||
        fail "The download is damaged, nothing was changed"
    mkdir -p "$W/files" && tar -xzf "$W/package" -C "$W/files" || fail "Cannot unpack, nothing was changed"
    (cd "$W/files" && find . -type f | sed 's|^\./||') > "$W/list"
    grep -qx kittycat/VERSION "$W/list" || fail "The package is incomplete, nothing was changed"
    while IFS= read -r f; do
        case $f in *.sh) sh -n "$W/files/$f" 2>/dev/null || fail "Broken script $f, nothing was changed";; esac
    done < "$W/list"

    rm -rf "${KC:?}/update/prev"; mkdir -p "$U/prev/files"; : > "$U/prev/list"; : > "$U/prev/added"
    restart=app
    while IFS= read -r f; do
        case $f in *.qmd|*.so) cmp -s "$W/files/$f" "$ROOT/$f" || restart=ui;;
            # until a restart AppLoad does not see a new manifest, and Qt goes on showing the old screens of an app
            */appload/*/manifest.json|*/appload/*/resources.rcc) cmp -s "$W/files/$f" "$ROOT/$f" || restart=ui;; esac
        if [ -f "$ROOT/$f" ]; then
            mkdir -p "$(dirname "$U/prev/files/$f")" && cp -p "$ROOT/$f" "$U/prev/files/$f" ||
                fail "Cannot keep the old version, nothing was changed"
            echo "$f" >> "$U/prev/list"
        else echo "$f" >> "$U/prev/added"; fi
    done < "$W/list"
    echo "$restart" > "$U/prev/restart"

    status installing "Installing $version..."
    : > "$U/installing"; sync
    if copy_in "$W/files" "$W/list" && activate "$restart" && healthy "$restart"; then
        rm -f "${KC:?}/update/installing"; rm -rf "${KC:?}/update/work"; sync
        status done "Updated to $version. Close KittyCat and open it again."
    else
        restore || fail "$version did not start and the old version could not be restored"
        fail "$version did not start; the old version is back"
    fi
}

LOCK=${KC_ROOT:-/tmp}/kc-update.lock
if [ -f "$LOCK" ] && kill -0 "$(cat "$LOCK")" 2>/dev/null; then echo "already running"; exit 1; fi
echo $$ > "$LOCK"
trap 'rm -f "${LOCK:?}"' EXIT

case ${1:-} in
    check) check;;
    apply) apply;;
    rollback)
        restore || fail "There is no previous version to go back to"
        rm -rf "${KC:?}/update/prev"
        status done "Back to version $(field version "$KC/VERSION"). Close KittyCat and open it again.";;
    *) echo "usage: $0 check|apply|rollback" >&2; exit 2;;
esac
