#!/bin/sh
# Unit test for files/inner/keydisk-wipe.sh. Runs as root on an OpenBSD
# host: a vnd(4)-backed FFS stands in for the outer root.
# Usage: sh test-keydisk-wipe.sh /path/to/keydisk-wipe.sh
set -eu

wipe=$1
t=$(mktemp -d)
vnd=
n=1048576
passed=0
failed=0

cleanup() {
	[ -f "$t/fstab.orig" ] && cp -p "$t/fstab.orig" /etc/fstab
	umount "$t/outer" 2>/dev/null || true
	[ -n "$vnd" ] && vnconfig -u "$vnd" 2>/dev/null
	rm -rf "$t"
}
trap cleanup EXIT

check() {
	name=$1
	shift
	if "$@"; then
		passed=$((passed + 1))
	else
		printf 'FAIL: %s\n' "$name"
		failed=$((failed + 1))
	fi
}

blocks=$((n / 512))
dd if=/dev/zero of="$t/zero" bs=512 count="$blocks" 2>/dev/null
dd if=/dev/random of="$t/kd.orig" bs=512 count="$blocks" 2>/dev/null

dd if=/dev/zero of="$t/outer.img" bs=1m count=64 2>/dev/null
vnd=$(vnconfig "$t/outer.img")
newfs -q "/dev/r${vnd}c" >/dev/null
mkdir "$t/outer"
mount "/dev/${vnd}c" "$t/outer"
mkdir "$t/outer/etc"
printf '%s %s\n' "$(sha256 -q "$t/kd.orig")" "$n" >"$t/outer/etc/keydisk.sha256"

# A directory with the same files that is not a mount point.
mkdir -p "$t/notmnt/etc" "$t/devdir"
cp "$t/outer/etc/keydisk.sha256" "$t/notmnt/etc/"

prepare() {
	mount -u -w "$t/outer"
	printf 'boot sr0a:/bsd\n' >"$t/outer/etc/boot.conf"
	mount -u -r "$t/outer"
	printf 'boot sr0a:/bsd\n' >"$t/notmnt/etc/boot.conf"
	cp "$t/kd.orig" "$t/kd"
}

run() {
	rc=0
	env WIPE_DEV="$t/kd" WIPE_OUTER="$1" sh "$wipe" >/dev/null 2>&1 || rc=$?
}

outer_ro() {
	mount | grep " on $t/outer " | grep -q read-only
}

logged() {
	cat /var/log/daemon /var/log/messages 2>/dev/null | grep keydisk-wipe | grep -q "$t/notmnt"
}

prepare
run "$t/outer"
check "normal: rc 0" [ "$rc" -eq 0 ]
check "normal: boot.conf removed" [ ! -e "$t/outer/etc/boot.conf" ]
check "normal: keydisk zeroed" cmp -s "$t/kd" "$t/zero"
check "normal: outer read-only again" outer_ro

prepare
run "$t/notmnt"
check "remount fails: rc 1" [ "$rc" -eq 1 ]
check "remount fails: keydisk kept" cmp -s "$t/kd" "$t/kd.orig"
check "remount fails: boot.conf kept" [ -e "$t/notmnt/etc/boot.conf" ]
check "remount fails: logged" logged

prepare
rc=0
env WIPE_DEV="$t/devdir/rsd9d" WIPE_OUTER="$t/outer" sh "$wipe" >/dev/null 2>&1 || rc=$?
check "missing node: created as a character device" [ -c "$t/devdir/rsd9d" ]
check "missing node: boot.conf reset before zeroing" [ ! -e "$t/outer/etc/boot.conf" ]

prepare
run "$t/outer"
run "$t/outer"
check "already wiped: rc 0" [ "$rc" -eq 0 ]
check "already wiped: keydisk zeroed" cmp -s "$t/kd" "$t/zero"

# The real boot path: /outer is noauto in fstab and not mounted yet.
prepare
cp -p /etc/fstab "$t/fstab.orig"
printf '/dev/%sc %s ffs ro,noauto 0 0\n' "$vnd" "$t/outer" >>/etc/fstab
umount "$t/outer"
run "$t/outer"
check "unmounted outer: rc 0" [ "$rc" -eq 0 ]
check "unmounted outer: keydisk zeroed" cmp -s "$t/kd" "$t/zero"
check "unmounted outer: left mounted read-only" outer_ro
check "unmounted outer: boot.conf removed" [ ! -e "$t/outer/etc/boot.conf" ]
cp -p "$t/fstab.orig" /etc/fstab

printf 'keydisk-wipe: %d passed, %d failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
