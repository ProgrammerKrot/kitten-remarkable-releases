#!/bin/sh
# Runs on the tablet: test_update_on_tablet.sh FOLDER, where FOLDER has kc-update.sh, update.pub and rel/
# (the three release files). Works in /tmp/kc-test only, restarts nothing.
D=$1; T=/tmp/kc-test; bad=0
setup() {
    rm -rf /tmp/kc-test; mkdir -p $T/kittycat $T/rel
    cp "$D"/rel/* $T/rel/; cp "$D/update.pub" $T/kittycat/; echo old > $T/kittycat/kcd.sh
    printf 'version=0.0.1\nbuild=1\n' > $T/kittycat/VERSION
}
upd() { KC_ROOT=$T KC_SRC=$T/rel sh "$D/kc-update.sh" "$1" 2>&1 | tail -n 1; }
is() { # name expected-pattern actual
    case $3 in $2) echo "ok   $1";; *) echo "FAIL $1: $3"; bad=1;; esac
}
unchanged() { [ "$(cat $T/kittycat/kcd.sh)" = old ] && grep -q build=1$ $T/kittycat/VERSION && echo same || echo changed; }

setup; is "check finds the release" "available:*" "$(upd check)"
is "update installs" "done: Updated*" "$(upd apply)"
is "files are replaced" changed "$(unchanged)"
is "scripts stay executable" yes "$([ -x $T/kittycat/kcd.sh ] && echo yes)"
is "second check is current" "current:*" "$(upd apply)"
is "going back" "done: Back to version 0.0.1*" "$(upd rollback)"
is "old files are back" same "$(unchanged)"
is "added files are gone" yes "$([ ! -e $T/kitten-poll.sh ] && echo yes)"
is "nothing more to go back to" "failed:*" "$(upd rollback)"

setup; echo x >> $T/rel/latest.txt
is "changed manifest is refused" "failed:*not signed*" "$(upd apply)"; is "  nothing changed" same "$(unchanged)"
setup; f=$(ls $T/rel/*.tar.gz); echo x >> "$f"
is "changed package is refused" "failed:*damaged*" "$(upd apply)"; is "  nothing changed" same "$(unchanged)"
setup; printf 'version=9.9.9\nbuild=9009009\n' > $T/kittycat/VERSION
is "older release is ignored" "current:*" "$(upd apply)"
setup; export KC_TEST_HEALTH=1
is "version that does not start is undone" "failed:*old version is back" "$(upd apply)"; is "  nothing changed" same "$(unchanged)"
unset KC_TEST_HEALTH
setup; upd apply >/dev/null; : > $T/kittycat/update/installing; printf 'version=0\nbuild=0\n' > $T/kittycat/VERSION
is "interrupted update is repeated" "done: Updated*" "$(upd apply)"
rm -rf /tmp/kc-test
[ $bad = 0 ] && echo "ALL PASSED"
exit $bad
