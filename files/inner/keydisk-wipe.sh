#!/bin/sh
# Inner boot hook, run from /etc/rc.securelevel: after netstart, before sshd.
#
# Resets the outer boot.conf so the next boot lands in the outer system, then
# zeroes the keydisk. If boot.conf cannot be reset, the keydisk stays where it
# is and the failure goes to syslog. A boot.conf that names sr0a with the
# keydisk zeroed would still boot: the loader skips a keydisk volume whose
# keydisk is gone and boots the outer system (checked in the lab).
set -u

dev=${WIPE_DEV:-/dev/rsd0d}
outer=${WIPE_OUTER:-/outer}

warn() {
	logger -p daemon.err -t keydisk-wipe "$*"
	echo "keydisk-wipe: $*" >&2
}

# build-inner leaves the chunk disk's nodes out of the inner /dev (they keep
# the volume's filesystem busy at build time), so make them here.
if [ ! -e "$dev" ]; then
	unit=${dev##*/}
	unit=${unit#r}
	unit=${unit%?}
	(cd "${dev%/*}" && sh /dev/MAKEDEV "$unit") >/dev/null 2>&1 || true
fi

# /outer is noauto in the inner fstab: its nodes do not exist before this.
if mount | grep -q " on $outer type "; then
	mounted=yes
	mount -u -w "$outer" 2>/dev/null || mounted=
else
	fsck -p "$outer" >/dev/null 2>&1 || true
	mounted=yes
	mount -w "$outer" 2>/dev/null || mounted=
fi
if [ -z "$mounted" ]; then
	warn "cannot mount $outer read-write to reset boot.conf, keydisk left in place"
	exit 1
fi

bytes=
read -r _ bytes _ <"$outer/etc/keydisk.sha256" 2>/dev/null
case $bytes in
'' | *[!0-9]*) bytes=0 ;;
esac
if [ "$bytes" -eq 0 ] || [ $((bytes % 512)) -ne 0 ]; then
	mount -u -r "$outer" 2>/dev/null
	warn "no valid keydisk size in $outer/etc/keydisk.sha256, keydisk left in place"
	exit 1
fi
blocks=$((bytes / 512))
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
