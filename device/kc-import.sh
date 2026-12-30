#!/bin/sh
# kc-import.sh FILE.pdf|FILE.epub  -- upload a file into the tablet library through xochitl's own
# USB web interface (needs "USB web interface" on). Pure busybox: printf + nc, no extra tools.
# On success the file is moved to import/done/. Prints one status line.
set -u
f=$1
# the web interface uploads into the folder that was browsed last: select the library root first
wget -q -T 8 -O /dev/null http://10.11.99.1/documents/ 2>/dev/null
[ -f "$f" ] || { echo "no such file: $f"; exit 2; }
case "$f" in
  *.pdf|*.PDF) mime=application/pdf;;
  *.epub|*.EPUB) mime=application/epub+zip;;
  *) echo "only .pdf and .epub are supported"; exit 2;;
esac
name=$(basename "$f" | tr -d '"\r\n')
b="----kittycat$$"
w=$(mktemp -d /tmp/kc-import.XXXXXX) || exit 1
trap 'rm -rf "$w"' EXIT
printf -- '--%s\r\nContent-Disposition: form-data; name="file"; filename="%s"\r\nContent-Type: %s\r\n\r\n' "$b" "$name" "$mime" > "$w/head"
printf -- '\r\n--%s--\r\n' "$b" > "$w/tail"
len=$(( $(wc -c < "$w/head") + $(wc -c < "$f") + $(wc -c < "$w/tail") ))
{
  printf 'POST /upload HTTP/1.1\r\nHost: 10.11.99.1\r\nOrigin: http://10.11.99.1\r\nReferer: http://10.11.99.1/\r\n'
  printf 'Content-Type: multipart/form-data; boundary=%s\r\nContent-Length: %s\r\nConnection: close\r\n\r\n' "$b" "$len"
  cat "$w/head" "$f" "$w/tail"
} > "$w/req"
# keep stdin open until the server has answered, then nc exits on its own
resp=$( (cat "$w/req"; sleep 3) | nc 10.11.99.1 80 2>/dev/null | head -n 1 | tr -d '\r')
case "$resp" in
  *" 201 "*|*" 200 "*)
    d=$(dirname "$f")/done; mkdir -p "$d"; mv "$f" "$d/"
    echo "imported: $name";;
  *) echo "upload failed: ${resp:-no answer (is USB web interface on?)}"; exit 1;;
esac
