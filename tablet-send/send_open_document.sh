#!/bin/sh
# Send one document from the tablet to the platform: a PDF with its handwriting,
# or a notebook. The service draws the strokes and stores the result as a PDF.
#
# Usage:
#   send_open_document.sh [document-uuid]
#
# The share-menu button passes the uuid. Without one the script reads
# /tmp/kitten-open-uuid, then the files xochitl has open, then the document
# whose pen file changed last.
#
# Environment (read from /home/root/kitten.env when present):
#   KITTEN_DIRECT_API       default https://dev.smartkitten.net/remarkable-api
#   KITTEN_REMARKABLE_API   used when the direct address does not answer
#   KITTEN_UPLOAD_TOKEN     optional X-Upload-Token
#   TABLET_NAME             device name, default hostname

set -eu

if [ -f /home/root/kitten.env ]; then
    # shellcheck disable=SC1091
    . /home/root/kitten.env
fi

DIRECT="${KITTEN_DIRECT_API:-https://dev.smartkitten.net/remarkable-api}"
FALLBACK="${KITTEN_REMARKABLE_API:-}"
TOKEN="${KITTEN_UPLOAD_TOKEN:-}"
NAME="${TABLET_NAME:-$(hostname 2>/dev/null || echo remarkable)}"
NAME=$(printf '%s' "$NAME" | tr -cd 'A-Za-z0-9._-')
if [ -z "$NAME" ]; then
    NAME="remarkable"
fi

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
    echo "ERROR: xochitl directory not found" >&2
    return 1
}

file_type() {
    sed -n 's/.*"fileType"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$DATA/$1.content" 2>/dev/null | head -n 1
}

sendable() {
    uuid_ok "$1" || return 1
    [ -f "$DATA/$1.content" ] || return 1
    case "$(file_type "$1")" in
        pdf) [ -f "$DATA/$1.pdf" ] ;;
        notebook) return 0 ;;
        *) return 1 ;;
    esac
}

xochitl_pid() {
    pid=$(pidof xochitl 2>/dev/null | awk '{print $1}')
    if [ -n "$pid" ]; then
        echo "$pid"
        return 0
    fi
    ps | awk '/[x]ochitl/ {print $1; exit}'
}

open_from_process() {
    pid=$(xochitl_pid)
    [ -n "$pid" ] || return 1
    listing=$( { ls -l "/proc/$pid/fd" 2>/dev/null; cat "/proc/$pid/maps" 2>/dev/null; } || true )
    for candidate in $(printf '%s\n' "$listing" \
        | sed -n 's/.*\([0-9a-fA-F]\{8\}-[0-9a-fA-F]\{4\}-[0-9a-fA-F]\{4\}-[0-9a-fA-F]\{4\}-[0-9a-fA-F]\{12\}\).*/\1/p' \
        | sort | uniq -c | sort -rn | awk '{print $2}'); do
        if sendable "$candidate"; then
            echo "$candidate"
            return 0
        fi
    done
    return 1
}

# Paper Pro does not keep the open document in xochitl's file list.
# The pen file written most recently belongs to the document being worked on.
newest_stroke() {
    for newest in $(ls -t "$DATA"/*/*.rm 2>/dev/null | head -n 20); do
        id=$(basename "$(dirname "$newest")")
        if sendable "$id"; then
            echo "$id"
            return 0
        fi
    done
    return 1
}

resolve_uuid() {
    if [ -n "${1:-}" ] && sendable "$1"; then
        echo "$1"
        return 0
    fi
    if [ -f /tmp/kitten-open-uuid ]; then
        stored=$(tr -d '[:space:]' < /tmp/kitten-open-uuid)
        if sendable "$stored"; then
            echo "$stored"
            return 0
        fi
    fi
    open_from_process && return 0
    newest_stroke
}

pause() {
    sleep 0.02 2>/dev/null || usleep 20000
}

# s_client silently sends nothing when it reads more than 16 KB of input at
# once, so the request is fed in small pieces after the handshake has finished.
paced_cat() {
    file=$1
    size=$(wc -c < "$file" | tr -d ' ')
    sleep "$2"
    block=0
    while [ $((block * 8192)) -lt "$size" ]; do
        dd if="$file" bs=8192 skip=$block count=1 2>/dev/null
        pause
        block=$((block + 1))
    done
}

# Busybox wget cannot agree on a cipher with the server, openssl can.
post_tls() {
    url=$1
    body=$2
    dest=$3
    rest=${url#https://}
    host=${rest%%/*}
    path="/${rest#*/}"
    length=$(wc -c < "$body" | tr -d ' ')
    {
        printf 'POST %s HTTP/1.0\r\nHost: %s\r\nConnection: close\r\n' "$path" "$host"
        printf 'Content-Type: text/plain\r\nContent-Length: %s\r\n' "$length"
        [ -n "$TOKEN" ] && printf 'X-Upload-Token: %s\r\n' "$TOKEN"
        printf '\r\n'
    } > "$dest.req"
    cat "$body" >> "$dest.req"
    # A slow handshake still swallows the request; the server drops duplicates.
    for wait in 2 4 6; do
        paced_cat "$dest.req" "$wait" | openssl s_client -quiet -connect "$host:443" -servername "$host" > "$dest.raw" 2> "$dest.err"
        [ -s "$dest.raw" ] && break
    done
    tr -d '\r' < "$dest.raw" | sed '1,/^$/d' > "$dest"
    if head -n 1 "$dest.raw" | grep -q ' 200 '; then
        return 0
    fi
    echo "$host answered: $(head -n 1 "$dest.raw" | tr -d '\r')" >&2
    [ -s "$dest.raw" ] || tail -n 3 "$dest.err" >&2
    return 1
}

post_wget() {
    url=$1
    body=$2
    dest=$3
    set -- -q -O "$dest" --no-check-certificate --header="Content-Type: text/plain" --post-file="$body"
    [ -n "$TOKEN" ] && set -- "$@" --header="X-Upload-Token: $TOKEN"
    wget "$@" "$url"
}

post_text() {
    case "$1" in
        https://*)
            if command -v openssl >/dev/null 2>&1; then
                post_tls "$@"
                return
            fi
            ;;
    esac
    post_wget "$@"
}

DATA=$(find_data)
UUID=$(resolve_uuid "${1:-}") || true
if ! uuid_ok "${UUID:-}"; then
    echo "ERROR: no PDF or notebook to send was found." >&2
    echo "Open it on the tablet, then run: $0 <document-uuid>" >&2
    exit 2
fi

tmpdir="${TMPDIR:-/tmp}/kitten-send-$$"
mkdir -p "$tmpdir"
trap 'rm -rf "$tmpdir"' EXIT

items="$UUID.content"
for extra in "$UUID.pdf" "$UUID.metadata" "$UUID.pagedata" "$UUID"; do
    if [ -e "$DATA/$extra" ]; then
        items="$items $extra"
    fi
done
# shellcheck disable=SC2086
tar -cf "$tmpdir/document.tar" -C "$DATA" $items

# A tar is full of NUL bytes, which neither wget nor a shell pipe keeps intact.
if command -v base64 >/dev/null 2>&1; then
    base64 "$tmpdir/document.tar" > "$tmpdir/document.b64"
else
    openssl base64 -A -in "$tmpdir/document.tar" -out "$tmpdir/document.b64"
fi

for api in "$DIRECT" "$FALLBACK"; do
    [ -n "$api" ] || continue
    if post_text "$api/remarkable/pdf/return/base64?device_name=$NAME" "$tmpdir/document.b64" "$tmpdir/reply.json"; then
        cat "$tmpdir/reply.json"
        echo
        exit 0
    fi
done
echo "ERROR: the platform did not accept $UUID" >&2
cat "$tmpdir/reply.json" >&2 2>/dev/null || true
exit 1
