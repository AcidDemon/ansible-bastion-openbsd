#!/bin/sh
# Forced command for the unlock key on the outer system.
#
# Reads the keydisk image on stdin and writes it straight to the keydisk
# partition, so it never touches a filesystem. If the image matches the hash
# recorded at enrollment, points the boot loader at the inner volume and
# reboots. Otherwise clears the partition again and leaves boot.conf alone.
#
# Mode comes from SSH_ORIGINAL_COMMAND (the client's command line) or $1:
# empty boots the inner kernel, "upgrade" boots /bsd.upgrade first.
set -eu

dev=${UNLOCK_DEV:-/dev/rsd0d}
bootconf=${UNLOCK_BOOTCONF:-/etc/boot.conf}
hashfile=${UNLOCK_HASHFILE:-/etc/keydisk.sha256}
reboot=${UNLOCK_REBOOT:-/sbin/reboot}

if [ -n "${SSH_ORIGINAL_COMMAND+set}" ]; then
	mode=$SSH_ORIGINAL_COMMAND
else
	mode=${1:-}
fi

case $mode in
'' | upgrade) ;;
*)
	echo "unlock: unknown mode" >&2
	exit 2
	;;
esac

die() {
	echo "unlock: $*" >&2
	exit 1
}

[ -r "$hashfile" ] || die "$hashfile missing, keydisk not enrolled"
read -r want bytes _ <"$hashfile" || die "$hashfile unreadable"
case $want in
'' | *[!0-9a-f]*) die "bad hash in $hashfile" ;;
esac
[ ${#want} -eq 64 ] || die "bad hash in $hashfile"
case $bytes in
'' | *[!0-9]*) die "bad size in $hashfile" ;;
esac
{ [ "$bytes" -gt 0 ] && [ $((bytes % 512)) -eq 0 ]; } || die "bad size in $hashfile"
blocks=$((bytes / 512))

clear_keydisk() {
	dd if=/dev/zero of="$dev" bs=512 count="$blocks" conv=notrunc 2>/dev/null
}

# Different ibs and obs make dd collect short pipe reads into full blocks.
if ! dd of="$dev" ibs=4k obs=64k conv=notrunc 2>/dev/null; then
	clear_keydisk
	die "writing the keydisk failed, keydisk cleared"
fi

got=$(dd if="$dev" bs=512 count="$blocks" 2>/dev/null | sha256 -q)
if [ "$got" != "$want" ]; then
	clear_keydisk
	die "image does not match enrollment, keydisk cleared"
fi

if [ "$mode" = upgrade ]; then
	printf 'boot sr0a:/bsd.upgrade\nboot sr0a:/bsd\n' >"$bootconf"
else
	printf 'boot sr0a:/bsd\n' >"$bootconf"
fi
sync
# The connection drops with the reboot; this line is how bin/unlock tells
# success from failure.
echo "unlock: keydisk accepted, rebooting into the inner system" >&2
exec "$reboot"
