#!/bin/sh
# Attach the inner volume built on <disk>, print facts about it as key=value
# lines, then detach. Used by tests/test-build-inner.yml.
# Usage: sh inspect-inner.sh <disk> <host ed25519 pubkey of the build host>
set -eu

disk=$1
hostkey=$2
mnt=$(mktemp -d)
vol=

mounted=

cleanup() {
	for m in $mounted; do
		umount "$m" 2>/dev/null || true
	done
	[ -n "$vol" ] && bioctl -d "$vol" 2>/dev/null
	rmdir "$mnt" 2>/dev/null || true
}
trap cleanup EXIT

out=$(bioctl -c C -k "${disk}d" -l "${disk}e" softraid0 2>&1)
vol=$(printf '%s\n' "$out" | sed -n 's/.*attached as \(sd[0-9]*\).*/\1/p')
[ -n "$vol" ] || { echo "attach=failed $out"; exit 1; }
echo "attach=ok"

duid=$(disklabel "$vol" | awk '/^duid:/ {print $2}')
mount -r "$duid.a" "$mnt"
mounted=$mnt
while read -r spec mp fs opts _; do
	[ "$fs" = ffs ] && [ "$mp" != / ] || continue
	case $opts in *noauto*) continue ;; esac
	mount -r "$spec" "$mnt$mp"
	mounted="$mnt$mp $mounted"
done <"$mnt/etc/fstab"

echo "bsd=$([ -f "$mnt/bsd" ] && echo yes || echo no)"
echo "hostname=$(cat "$mnt/etc/myname")"
echo "outer_ro=$(awk '$2 == "/outer" && $4 ~ /(^|,)ro(,|$)/ {print "yes"}' "$mnt/etc/fstab")"
echo "outer_noauto=$(awk '$2 == "/outer" && $4 ~ /(^|,)noauto(,|$)/ && $6 == "0" {print "yes"}' "$mnt/etc/fstab")"
echo "devpaths=$(grep -c '^/dev/sd' "$mnt/etc/fstab" || true)"
echo "wipe_hook=$(grep -c 'sh /usr/local/libexec/keydisk-wipe' "$mnt/etc/rc.securelevel" || true)"
echo "wipe_script=$([ -s "$mnt/usr/local/libexec/keydisk-wipe" ] && echo yes || echo no)"
inner_key=$(cut -d' ' -f2 "$mnt/etc/ssh/ssh_host_ed25519_key.pub")
echo "hostkey_differs=$([ "$inner_key" != "$hostkey" ] && echo yes || echo no)"
echo "stdio_h=$([ -e "$mnt/usr/include/stdio.h" ] && echo present || echo absent)"
echo "clang=$([ -x "$mnt/usr/bin/clang" ] && echo present || echo absent)"
echo "root_pw=$(awk -F: '$1 == "root" {print ($2 == "" ? "empty" : "set")}' "$mnt/etc/master.passwd")"
echo "kernel_sha=$([ -s "$mnt/var/db/kernel.SHA256" ] && echo yes || echo no)"
