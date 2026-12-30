#!/bin/sh
# Run at boot by kitten-boot.service: xovi for the Send to Kitten menu entry,
# then the poller that installs PDFs sent from the web.

XOVI=/home/root/xovi
QRR=$XOVI/exthome/qt-resource-rebuilder
version=$(sed -n 's/^IMG_VERSION="\(.*\)"/\1/p' /etc/os-release)

# A hashtable from another OS build patches the wrong QML; keep the stock UI then.
if [ -s "$QRR/hashtab" ] && [ "$(cat "$QRR/hashtab.version" 2>/dev/null)" = "$version" ]; then
    bash "$XOVI/start"
else
    echo "xovi not started: hashtable is not for OS $version, run install.sh again" >&2
fi

/home/root/kitten-poll.sh start
