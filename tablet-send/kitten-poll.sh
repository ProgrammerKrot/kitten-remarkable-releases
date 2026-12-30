#!/bin/sh
# Install the PDFs the platform is holding for this tablet, without being asked.
#
# Usage:
#   kitten-poll.sh start   run in the background as the kitten-poll unit
#   kitten-poll.sh stop    stop the background unit
#   kitten-poll.sh once    check one time and exit
#   kitten-poll.sh run     check forever in the foreground
#   kitten-poll.sh handle  ask the platform for this tablet's @handle and print it
#
# The handle is what people type in the web to send to this tablet. It is kept
# in /home/root/kitten-handle, where the Send to Kitten menu entry reads it.
#
# Environment (read from /home/root/kitten.env when present):
#   KITTEN_DIRECT_API       default https://dev.smartkitten.net/remarkable-api
#   KITTEN_REMARKABLE_API   used when the direct address does not answer
#   KITTEN_UPLOAD_TOKEN     optional X-Upload-Token
#   KITTEN_POLL_SECONDS     default 30
#   TABLET_NAME             device name the platform sends to, default hostname

set -u

SELF=$(readlink -f "$0")

if [ -f /home/root/kitten.env ]; then
    # shellcheck disable=SC1091
    . /home/root/kitten.env
fi

DIRECT="${KITTEN_DIRECT_API:-https://dev.smartkitten.net/remarkable-api}"
FALLBACK="${KITTEN_REMARKABLE_API:-}"
TOKEN="${KITTEN_UPLOAD_TOKEN:-}"
INTERVAL="${KITTEN_POLL_SECONDS:-30}"
NAME="${TABLET_NAME:-$(hostname 2>/dev/null || echo remarkable)}"
NAME=$(printf '%s' "$NAME" | tr -cd 'A-Za-z0-9._-')
if [ -z "$NAME" ]; then
    NAME="remarkable"
fi
HANDLE_FILE=/home/root/kitten-handle

log() {
    echo "$(date '+%H:%M:%S') $*"
}

uuid_ok() {
    echo "$1" | grep -Eq '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
}

find_data() {
    for path in /home/root/.local/share/remarkable/xochitl /home/root/.local/share/xochitl; do
        if [ -d "$path" ]; then
            echo "$path"
            return 0
        fi
    done
    return 1
}

# Busybox wget cannot agree on a cipher with the server, openssl can.
# Only text bodies go through here, so stripping the headers with sed is safe.
fetch_tls() {
    method=$1
    url=$2
    dest=$3
    rest=${url#https://}
    host=${rest%%/*}
    path="/${rest#*/}"
    [ "$rest" = "$host" ] && path="/"
    {
        printf '%s %s HTTP/1.0\r\nHost: %s\r\nConnection: close\r\nContent-Length: 0\r\n' "$method" "$path" "$host"
        [ -n "$TOKEN" ] && printf 'X-Upload-Token: %s\r\n' "$TOKEN"
        printf '\r\n'
    } | openssl s_client -quiet -connect "$host:443" -servername "$host" > "$dest.raw" 2> "$dest.err"
    if ! head -n 1 "$dest.raw" | grep -q ' 200 '; then
        status=$(head -n 1 "$dest.raw" | tr -d '\r')
        reason=$(grep -v -e '^depth=' -e '^verify' "$dest.err" | tail -n 1)
        log "$host did not answer: ${status:-${reason:-no reply}}"
        rm -f "$dest.raw" "$dest.err"
        return 1
    fi
    rm -f "$dest.err"
    tr -d '\r' < "$dest.raw" | sed '1,/^$/d' > "$dest"
    rm -f "$dest.raw"
}

fetch_wget() {
    method=$1
    url=$2
    dest=$3
    set -- -q -O "$dest" --no-check-certificate
    [ -n "$TOKEN" ] && set -- "$@" --header="X-Upload-Token: $TOKEN"
    [ "$method" = "POST" ] && set -- "$@" --post-data=ok
    wget "$@" "$url"
}

fetch() {
    case "$2" in
        https://*)
            if command -v openssl >/dev/null 2>&1; then
                fetch_tls "$@"
                return
            fi
            ;;
    esac
    fetch_wget "$@"
}

decode_package() {
    text=$1
    tar_out=$2
    if tar -tf "$text" >/dev/null 2>&1; then
        cp "$text" "$tar_out"
    elif command -v base64 >/dev/null 2>&1; then
        base64 -d "$text" > "$tar_out"
    else
        openssl base64 -d -A -in "$text" -out "$tar_out"
    fi
}

refresh_handle() {
    work=$1
    for candidate in "$DIRECT" "$FALLBACK"; do
        [ -n "$candidate" ] || continue
        fetch POST "$candidate/remarkable/pdf/handle?device_name=$NAME" "$work/handle.json" || continue
        handle=$(sed -n 's/.*"handle"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$work/handle.json")
        echo "$handle" | grep -Eq '^[a-z][a-z0-9_]{4,31}$' || continue
        if [ "$(cat "$HANDLE_FILE" 2>/dev/null)" != "$handle" ]; then
            printf '%s\n' "$handle" > "$HANDLE_FILE"
            log "this tablet is @$handle"
        fi
        return 0
    done
    return 1
}

check_once() {
    data=$(find_data) || {
        log "xochitl directory not found"
        return 0
    }
    work="${TMPDIR:-/tmp}/kitten-poll"
    rm -rf "$work"
    mkdir -p "$work"

    api=""
    for candidate in "$DIRECT" "$FALLBACK"; do
        [ -n "$candidate" ] || continue
        if fetch GET "$candidate/remarkable/pdf/outbox?device_name=$NAME" "$work/outbox.json"; then
            api=$candidate
            break
        fi
    done
    if [ -z "$api" ]; then
        rm -rf "$work"
        return 0
    fi
    # The outbox carries the current handle, so a rename in the web shows up here.
    handle=$(tr ',' '\n' < "$work/outbox.json" | sed -n 's/.*"handle"[[:space:]]*:[[:space:]]*"\([a-z0-9_]*\)".*/\1/p' | head -n 1)
    if echo "$handle" | grep -Eq '^[a-z][a-z0-9_]{4,31}$'; then
        if [ "$(cat "$HANDLE_FILE" 2>/dev/null)" != "$handle" ]; then
            printf '%s\n' "$handle" > "$HANDLE_FILE"
            log "this tablet is @$handle"
        fi
    elif [ ! -s "$HANDLE_FILE" ]; then
        refresh_handle "$work" || true
    fi

    installed=0
    ids=$(tr ',' '\n' < "$work/outbox.json" | sed -n 's/.*"document_uuid"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
    for id in $ids; do
        uuid_ok "$id" || continue
        if ! fetch GET "$api/remarkable/pdf/outbox/$id/package?format=base64" "$work/$id.b64"; then
            log "download failed for $id"
            continue
        fi
        if ! decode_package "$work/$id.b64" "$work/$id.tar" || ! tar -xf "$work/$id.tar" -C "$data"; then
            log "could not unpack $id"
            continue
        fi
        fetch POST "$api/remarkable/pdf/outbox/$id/done" "$work/done.json" || true
        installed=$((installed + 1))
        log "installed $id from $api"
    done
    rm -rf "$work"

    if [ "$installed" -gt 0 ]; then
        systemctl restart xochitl >/dev/null 2>&1 || true
    fi
}

case "${1:-run}" in
    start)
        systemctl stop kitten-poll >/dev/null 2>&1 || true
        systemctl reset-failed kitten-poll >/dev/null 2>&1 || true
        systemd-run --unit=kitten-poll --property=Restart=always "$SELF" run
        ;;
    stop)
        systemctl stop kitten-poll
        ;;
    once)
        check_once
        ;;
    handle)
        work="${TMPDIR:-/tmp}/kitten-handle"
        mkdir -p "$work"
        refresh_handle "$work" || log "the platform did not give a handle"
        rm -rf "$work"
        [ -s "$HANDLE_FILE" ] && echo "@$(cat "$HANDLE_FILE")"
        ;;
    run)
        log "checking for $NAME every ${INTERVAL}s"
        # Once per start, so a handle changed on the platform reaches the menu.
        mkdir -p "${TMPDIR:-/tmp}/kitten-handle"
        refresh_handle "${TMPDIR:-/tmp}/kitten-handle" || true
        rm -rf "${TMPDIR:-/tmp}/kitten-handle"
        while true; do
            check_once
            sleep "$INTERVAL"
        done
        ;;
    *)
        echo "usage: $0 start|stop|once|run|handle" >&2
        exit 2
        ;;
esac
