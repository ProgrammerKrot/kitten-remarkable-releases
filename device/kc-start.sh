#!/bin/sh
# kc-start.sh [share-on|share-off]  - (re)creates KittyCat's systemd socket units (they live in /run, so this runs at every xovi start)
KC=/home/root/kittycat
U=/run/systemd/system
mkdir -p $U
cat > $U/kcd-local.socket <<X
[Unit]
Description=KittyCat local API
[Socket]
ListenStream=127.0.0.1:8750
Accept=yes
[Install]
WantedBy=sockets.target
X
cat > $U/kcd-local@.service <<X
[Unit]
Description=KittyCat local API connection
[Service]
ExecStart=$KC/kcd.sh local
StandardInput=socket
StandardOutput=socket
StandardError=null
X
cat > $U/kcd-share.socket <<X
[Unit]
Description=KittyCat shared API (token protected)
[Socket]
ListenStream=0.0.0.0:8751
Accept=yes
X
cat > $U/kcd-share@.service <<X
[Unit]
Description=KittyCat shared API connection
[Service]
ExecStart=$KC/kcd.sh share
StandardInput=socket
StandardOutput=socket
StandardError=null
X
systemctl daemon-reload
case $1 in
    share-on)  systemctl start kcd-share.socket && echo "share on: port 8751";;
    share-off) systemctl stop kcd-share.socket && echo "share off";;
    *) systemctl start kcd-local.socket && echo "local api on 127.0.0.1:8750";;
esac
