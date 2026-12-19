#!/bin/sh
# Build the inner system from the running outer system.
#
# Adds a keydisk partition <disk>d and a CRYPTO chunk <disk>e in the free
# space behind the outer root, creates the softraid volume, and installs a
# signify-verified OpenBSD into it with the settings from CONF. The keydisk
# stays on <disk>d until enrollment copies and clears it.
#
# The volume stays attached at the end. bioctl -d writes BIOC_SCNOAUTOASSEMBLE
# into its metadata (sr_ioctl_deleteraid), after which the kernel never
# assembles it at boot again and the inner kernel cannot find its root.
#
# Sizing, measured on 8.0 (2026-11-21): a running system uses about 1.9 GB
# under /usr once the kernel relink tree is unpacked, and a sysupgrade with a
# 2G /usr died with "file system full". The template gives /usr 4G.
#
# Exit status: 0 done, 3 refused (a softraid volume or RAID partitions
# already exist), 4 sets could not be fetched or verified (disk untouched),
# 64 usage, anything else a failure part-way through.
#
# Usage: build-inner.sh -c CONF DISK
set -eu

usage() {
	echo "usage: build-inner.sh -c conf disk" >&2
	exit 64
}

conf=
while getopts c: opt; do
	case $opt in
	c) conf=$OPTARG ;;
	*) usage ;;
	esac
done
shift $((OPTIND - 1))
{ [ $# -eq 1 ] && [ -n "$conf" ]; } || usage
disk=$1

# shellcheck source=/dev/null
. "$conf"
for v in INNER_HOSTNAME ADMIN_USER ADMIN_PUBKEY ADMIN_PWHASH SETS_URL \
	INNER_SETS KEYDISK_SIZE INNER_TEMPLATE WIPE_SCRIPT SIGNIFY_PUB; do
	eval "val=\${$v:-}"
	if [ -z "$val" ]; then
		echo "build-inner: $v not set in $conf" >&2
		exit 64
	fi
done

say() {
	echo "build-inner: $*" >&2
}

fail() {
	say "$*"
	exit 1
}

# mktemp -d makes a root-only (0700) directory, so nobody can swap a set
# between the signature check and extraction. /var/tmp holds the 600 MB.
work=$(mktemp -d /var/tmp/build-inner.XXXXXXXXXX)
sets=$work/sets
mnt=/mnt
vol=
mounted=

cleanup() {
	rc=$?
	for m in $mounted; do
		umount "$m" 2>/dev/null || true
	done
	if [ -n "$vol" ]; then
		bioctl -d "$vol" 2>/dev/null || true
	fi
	rm -rf "$work"
	exit "$rc"
}
trap cleanup EXIT

if [ -n "$(bioctl softraid0 2>/dev/null)" ]; then
	say "a softraid volume already exists"
	exit 3
fi
if disklabel "$disk" | grep -q '^ *[a-p]: .*RAID'; then
	say "$disk already has RAID partitions"
	exit 3
fi

# Fetch and verify everything before the disk is touched.
mkdir "$sets"
for f in SHA256.sig $INNER_SETS; do
	if ! ftp -MV -o "$sets/$f" "$SETS_URL/$f" >/dev/null 2>&1; then
		say "cannot fetch $SETS_URL/$f"
		exit 4
	fi
done
# shellcheck disable=SC2086
if ! (cd "$sets" && signify -C -p "$SIGNIFY_PUB" -x SHA256.sig $INNER_SETS) >/dev/null 2>&1; then
	say "signature check of the sets failed"
	exit 4
fi

printf 'a d\n\n%s\nRAID\na e\n\n*\nRAID\nw\nq\n' "$KEYDISK_SIZE" |
	disklabel -E "$disk" >/dev/null 2>&1 || fail "disklabel -E $disk failed"
label=$(disklabel "$disk")
printf '%s\n' "$label" | grep -q '^ *d: .*RAID' || fail "partition ${disk}d not created"
printf '%s\n' "$label" | grep -q '^ *e: .*RAID' || fail "partition ${disk}e not created"

# Both partitions were just carved out of free space. Clear old softraid
# metadata (it sits in the first 40 KiB) so bioctl creates a new volume
# instead of assembling, or tripping over, an old one.
dd if=/dev/zero of="/dev/r${disk}d" bs=64k count=16 2>/dev/null
dd if=/dev/zero of="/dev/r${disk}e" bs=64k count=16 2>/dev/null
out=$(bioctl -c C -k "${disk}d" -l "${disk}e" softraid0 2>&1) || fail "bioctl: $out"
vol=$(printf '%s\n' "$out" | sed -n 's/.*attached as \(sd[0-9]*\).*/\1/p')
[ -n "$vol" ] || fail "no volume name in: $out"
[ -e "/dev/r${vol}c" ] || (cd /dev && sh MAKEDEV "$vol")

dd if=/dev/zero of="/dev/r${vol}c" bs=1m count=1 2>/dev/null
fdisk -iy "$vol" >/dev/null
disklabel -w -A -T "$INNER_TEMPLATE" -F "$work/fstab" "$vol" >/dev/null ||
	fail "disklabel -A on $vol failed"
duid=$(disklabel "$vol" | awk '/^duid:/ {print $2}')
outer_duid=$(disklabel "$disk" | awk '/^duid:/ {print $2}')

# disklabel -F names partitions as /dev/sdNx or duid.x; only the letter matters.
letter() {
	printf '%s' "${1#"${1%?}"}"
}

while read -r dev _ fs _; do
	[ "$fs" = ffs ] || continue
	newfs -q "/dev/r${vol}$(letter "$dev")" >/dev/null || fail "newfs $dev failed"
done <"$work/fstab"

# The template lists parents before children, so file order is mount order.
while read -r dev mp fs _; do
	[ "$fs" = ffs ] || continue
	mkdir -p "$mnt$mp"
	mount "/dev/${vol}$(letter "$dev")" "$mnt$mp" || fail "mount $dev on $mnt$mp failed"
	mounted="$mnt$mp $mounted"
done <"$work/fstab"

for f in $INNER_SETS; do
	case $f in
	*.tgz) tar -xzphf "$sets/$f" -C "$mnt" || fail "extracting $f failed" ;;
	bsd.mp) install -m 600 "$sets/$f" "$mnt/bsd" ;;
	bsd) install -m 600 "$sets/$f" "$mnt/bsd.sp" ;;
	bsd.rd) install -m 600 "$sets/$f" "$mnt/bsd.rd" ;;
	*) fail "unknown set $f" ;;
	esac
done
[ -f "$mnt/bsd" ] || fail "INNER_SETS has no bsd.mp"
tar -xzphf "$mnt/var/sysmerge/etc.tgz" -C "$mnt" || fail "extracting etc.tgz failed"
# Every MAKEDEV "all" target except the chunk disk: its nodes on this
# filesystem keep it busy, so umount fails. keydisk-wipe makes them at boot.
targets=$(sed -n '/^all)/,/;;/p' "$mnt/dev/MAKEDEV" | tr -s ' \t' '\n' |
	grep -v -x -e 'all)' -e R -e ';;' -e '' -e "$disk")
# shellcheck disable=SC2086
(cd "$mnt/dev" && sh MAKEDEV $targets)
rm -f "$mnt/var/run/ld.so.hints"

printf '%s\n' "$INNER_HOSTNAME" >"$mnt/etc/myname"
# Same machine, same NICs: the inner system uses the outer network config.
for f in /etc/hostname.* /etc/mygate; do
	if [ -e "$f" ]; then
		cp -p "$f" "$mnt/etc/"
	fi
done
printf '%s\n' "${SETS_URL%/*/*}" >"$mnt/etc/installurl"
ln -sf /usr/share/zoneinfo/UTC "$mnt/etc/localtime"

mount_opts() {
	case $1 in
	/) echo rw ;;
	/usr) echo rw,nodev ;;
	/usr/local) echo rw,wxallowed,nodev ;;
	/var/log/ssh-sessions) echo rw,nodev,nosuid,noexec ;;
	*) echo rw,nodev,nosuid ;;
	esac
}

{
	while read -r dev mp fs _; do
		case $fs in
		ffs)
			pass=2
			[ "$mp" = / ] && pass=1
			printf '%s.%s %s ffs %s 1 %s\n' "$duid" "$(letter "$dev")" "$mp" \
				"$(mount_opts "$mp")" "$pass"
			;;
		swap)
			printf '%s.%s none swap sw\n' "$duid" "$(letter "$dev")"
			;;
		esac
	done <"$work/fstab"
	printf '%s.a /outer ffs ro,nodev,nosuid,noexec,noauto 0 0\n' "$outer_duid"
} >"$mnt/etc/fstab"
mkdir -p "$mnt/outer"

printf 'permit persist :wheel\n' >"$mnt/etc/doas.conf"
chmod 600 "$mnt/etc/doas.conf"

install -d "$mnt/usr/local/libexec"
install -m 500 "$WIPE_SCRIPT" "$mnt/usr/local/libexec/keydisk-wipe"
printf 'sh /usr/local/libexec/keydisk-wipe\n' >"$mnt/etc/rc.securelevel"

cat >"$mnt/etc/ssh/sshd_config" <<EOF
Port 22
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
AuthorizedKeysFile .ssh/authorized_keys
AllowUsers $ADMIN_USER
Subsystem sftp /usr/libexec/sftp-server
EOF
ssh-keygen -A -f "$mnt" >/dev/null

chroot "$mnt" /usr/sbin/usermod -p '*' root
chroot "$mnt" /usr/sbin/useradd -m -G wheel -s /bin/ksh -p "$ADMIN_PWHASH" "$ADMIN_USER"
install -d -m 700 "$mnt/home/$ADMIN_USER/.ssh"
printf '%s\n' "$ADMIN_PUBKEY" >"$mnt/home/$ADMIN_USER/.ssh/authorized_keys"
chmod 600 "$mnt/home/$ADMIN_USER/.ssh/authorized_keys"
chroot "$mnt" /sbin/chown -R "$ADMIN_USER:$ADMIN_USER" "/home/$ADMIN_USER/.ssh"

dd if=/dev/random of="$mnt/etc/random.seed" bs=512 count=1 2>/dev/null
dd if=/dev/random of="$mnt/var/db/host.random" bs=65536 count=1 2>/dev/null
chmod 600 "$mnt/etc/random.seed" "$mnt/var/db/host.random"

# Same order as the installer: record the kernel hash, then relink.
sha256 "$mnt/bsd" | sed "s,$mnt,," >"$mnt/var/db/kernel.SHA256"
chmod 600 "$mnt/var/db/kernel.SHA256"
kdir=$mnt/usr/share/relink/kernel
if [ -f "$kdir.tgz" ]; then
	rm -rf "$kdir"
	mkdir -p "$kdir"
	chmod 700 "$kdir"
	tar -C "$kdir" -xzf "$kdir.tgz" GENERIC.MP
	rm -f "$kdir.tgz"
	chroot "$mnt" /bin/ksh -e -c \
		"cd /usr/share/relink/kernel/GENERIC.MP && make newbsd && make newinstall" \
		>/dev/null 2>&1 || say "kernel relink failed, rc(8) relinks at boot"
fi

sync
for m in $mounted; do
	if ! umount "$m"; then
		fstat -f "$m" >&2
		fail "umount $m failed"
	fi
done
mounted=
printf 'KEYDISK=%sd CHUNK=%se VOLUME=%s\n' "$disk" "$disk" "$vol"
vol=
