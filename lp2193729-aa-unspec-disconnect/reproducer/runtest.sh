#!/bin/bash
# LP#2193729 reproducer / fix validation. Run as a sudo-capable user (e.g. ubuntu)
# on the instance under test, from any directory:  ./runtest.sh [--no-firefox]
# Exit code: 0 = no regression and CVE semantics intact, 1 = something failed.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
NOFF=0; [ "${1:-}" = "--no-firefox" ] && NOFF=1
FAIL=0
fail() { echo "FAIL: $*"; FAIL=1; }
pass() { echo "PASS: $*"; }

echo "kernel: $(uname -rv)"
[ -r /sys/kernel/security/apparmor/features/network_v8/af_inet ] \
	&& echo "af_inet fine grained mediation: $(cat /sys/kernel/security/apparmor/features/network_v8/af_inet)" \
	|| echo "WARNING: kernel does not advertise network_v8/af_inet - bug cannot trigger"

# 1. Fake global IPv6 so glibc/firefox actually take the IPv6 path (no real v6 routing needed)
IF=$(ip -o -4 route show default | awk '{print $5; exit}')
if ! ip -6 addr show scope global | grep -q inet6; then
	sudo ip -6 addr add fc42:5009:ba4b:5ab0::1/64 dev "$IF" nodad
	sudo ip -6 route add default via fc42:5009:ba4b:5ab0::fffe dev "$IF"
	echo "added fake IPv6 fc42:5009:ba4b:5ab0::1/64 on $IF"
fi

# 2. Load test profiles with snapd's vendored parser and a chosen policy ABI
cp "$HERE"/sock_seq.py "$HERE"/sock_cp.py /tmp/
S=/snap/snapd/current/usr/lib/snapd
load() { sudo $S/apparmor_parser --config-file=$S/apparmor/parser.conf --base=$S/apparmor.d \
	--policy-features=$S/apparmor.d/abi/$1 -r "$HERE/profiles/$2" || fail "loading $2"; }
load 4.0    min-40        # old ABI: no fine grained inet -> never affected
load 4.0-ip min-40-ip     # af_inet ABI (what snapd uses) -> affected
load 4.0-ip min-nonet
load 4.0-ip min-denynet
load 4.0-ip min-peer
sudo dmesg -C

# 3. Regression check: connect/disconnect sequence like glibc getaddrinfo() rfc3484 sorting
PROFS="min-40 min-40-ip"
sudo aa-status 2>/dev/null | grep -q snap.firefox.firefox && PROFS="$PROFS snap.firefox.firefox"
for p in $PROFS; do
	echo "== sock_seq.py under $p"
	out=$(sudo aa-exec -p "$p" -- python3 /tmp/sock_seq.py); echo "$out"
	if echo "$out" | grep "AF_UNSPEC" | grep -q "Permission denied"; then
		fail "AF_UNSPEC disconnect denied under $p (LP#2193729 present)"
	else
		pass "AF_UNSPEC disconnect allowed under $p"
	fi
done

# 4. Real world check: firefox snap DNS (headless). Screenshot lands in the snap private /tmp.
if [ $NOFF = 0 ] && command -v firefox >/dev/null; then
	echo "== headless firefox"
	sudo rm -f /tmp/snap-private-tmp/snap.firefox/tmp/ff.png
	timeout 90 sudo -u "$(id -un)" firefox --headless --screenshot /tmp/ff.png https://example.com >/tmp/ff.log 2>&1
	rc=$?
	if sudo test -s /tmp/snap-private-tmp/snap.firefox/tmp/ff.png; then pass "firefox fetched page (exit $rc)"
	else fail "firefox could not fetch page (exit $rc, see /tmp/ff.log)"; fi
fi

echo "== AppArmor net denials"
sudo dmesg | grep DENIED | grep 'class="net"' | sed 's/.*apparmor=/apparmor=/' | cut -c1-300 | sort | uniq -c

# 5. CVE-2026-139110 semantics must be kept: socket connected while unconfined,
#    then change_profile to a restricted profile, then disconnect.
echo "== CVE check (connect unconfined -> change_profile -> AF_UNSPEC)"
check() { # profile peer expected(0|EPERM)
	r=$(sudo python3 -S /tmp/sock_cp.py "$1" "$2" 2>&1 | tail -1); echo "$r"
	case "$3" in
	0)     echo "$r" | grep -q "= 0$" || fail "$1 peer $2 expected allow" ;;
	EPERM) echo "$r" | grep -q "Permission denied" || fail "$1 peer $2 expected EPERM (CVE fix lost!)" ;;
	esac
}
check min-40      2a04:4e42::347     0
check min-40-ip   2a04:4e42::347     0
check min-nonet   2a04:4e42::347     EPERM
check min-denynet 2a04:4e42::347     EPERM
check min-peer    2a04:4e42::347     0
check min-peer    2a04:4e42:400::347 EPERM

echo
[ $FAIL = 0 ] && echo "RESULT: PASS" || echo "RESULT: FAIL"
exit $FAIL
