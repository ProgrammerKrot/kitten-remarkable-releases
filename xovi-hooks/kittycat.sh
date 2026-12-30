#!/bin/sh
# xovi post-start hook: bring up the KittyCat API (and the SmartKitten poller if autostart is on)
/home/root/kittycat/kc-start.sh >/dev/null 2>&1 &
[ -f /home/root/kittycat/kitten-autostart ] && ! systemctl is-active --quiet kitten-poll && /home/root/kitten-poll.sh start >/dev/null 2>&1 &
exit 0
