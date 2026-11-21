#!/bin/sh
# Inner boot hook, run from /etc/rc.securelevel: after netstart, before sshd.
#
# Resets the outer boot.conf so the next boot lands in the outer system, then
# zeroes the keydisk. The order matters. A boot.conf that names sr0a with no
# keydisk on disk stops the loader at a Passphrase: prompt that only the
# console can answer, so if boot.conf cannot be reset the keydisk stays where
# it is and the failure goes to syslog.
set -u

dev=${WIPE_DEV:-/dev/rsd0d}
outer=${WIPE_OUTER:-/outer}

warn() {
	logger -p daemon.err -t keydisk-wipe "$*"
	echo "keydisk-wipe: $*" >&2
}

bytes=
read -r _ bytes _ <"$outer/etc/keydisk.sha256" 2>/dev/null
case $bytes in
'' | *[!0-9]*)
	warn "no keydisk size in $outer/etc/keydisk.sha256, keydisk left in place"
	exit 1
	;;
esac
if [ "$bytes" -eq 0 ] || [ $((bytes % 512)) -ne 0 ]; then
	warn "bad keydisk size $bytes in $outer/etc/keydisk.sha256, keydisk left in place"
	exit 1
fi
blocks=$((bytes / 512))

if ! mount -u -w "$outer" 2>/dev/null; then
	warn "cannot remount $outer read-write to reset boot.conf, keydisk left in place"
	exit 1
fi
if ! rm -f "$outer/etc/boot.conf"; then
	mount -u -r "$outer" 2>/dev/null
	warn "cannot remove $outer/etc/boot.conf, keydisk left in place"
	exit 1
fi
sync
mount -u -r "$outer" 2>/dev/null || warn "cannot remount $outer read-only"

if ! dd if=/dev/zero of="$dev" bs=512 count="$blocks" conv=notrunc 2>/dev/null; then
	warn "zeroing $dev failed"
	exit 1
fi
want=$(dd if=/dev/zero bs=512 count="$blocks" 2>/dev/null | sha256 -q)
got=$(dd if="$dev" bs=512 count="$blocks" 2>/dev/null | sha256 -q)
if [ "$got" != "$want" ]; then
	warn "$dev does not read back as zeros"
	exit 1
fi
exit 0
