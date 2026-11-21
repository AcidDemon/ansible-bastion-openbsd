#!/bin/sh
# Unit test for files/outer/unlock.sh. Runs on an OpenBSD host against
# regular files standing in for the keydisk device.
# Usage: sh test-unlock.sh /path/to/unlock.sh
set -eu

unlock=$1
unset SSH_ORIGINAL_COMMAND || true
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
n=1048576
passed=0
failed=0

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
dd if=/dev/random of="$t/img" bs=512 count="$blocks" 2>/dev/null
dd if=/dev/random of="$t/other" bs=512 count="$blocks" 2>/dev/null
dd if="$t/img" of="$t/short" bs=1000 count=1 2>/dev/null
printf 'boot sr0a:/bsd\n' >"$t/want-normal"
printf 'boot sr0a:/bsd.upgrade\nboot sr0a:/bsd\n' >"$t/want-upgrade"
printf '#!/bin/sh\ntouch %s/rebooted\n' "$t" >"$t/reboot-stub"
chmod +x "$t/reboot-stub"

reset() {
	cp "$t/zero" "$t/kd"
	rm -f "$t/boot.conf" "$t/rebooted"
	printf '%s %s\n' "$(sha256 -q "$t/img")" "$n" >"$t/hash"
}

# run <stdin file> [env assignments...] [-- args...]
run() {
	input=$1
	shift
	rc=0
	env UNLOCK_DEV="$t/kd" UNLOCK_BOOTCONF="$t/boot.conf" \
		UNLOCK_HASHFILE="$t/hash" UNLOCK_REBOOT="$t/reboot-stub" \
		"$@" <"$input" >"$t/out" 2>&1 || rc=$?
}

untouched() {
	cmp -s "$t/kd" "$t/zero" && [ ! -e "$t/boot.conf" ] && [ ! -e "$t/rebooted" ]
}

reset
run "$t/img" sh "$unlock"
check "correct image: rc 0" [ "$rc" -eq 0 ]
check "correct image: keydisk written" cmp -s "$t/kd" "$t/img"
check "correct image: boot.conf" cmp -s "$t/boot.conf" "$t/want-normal"
check "correct image: rebooted" [ -e "$t/rebooted" ]
check "correct image: says so before rebooting" grep -q 'keydisk accepted' "$t/out"

reset
run "$t/other" sh "$unlock"
check "wrong image: rc 1" [ "$rc" -eq 1 ]
check "wrong image: untouched" untouched

reset
run "$t/short" sh "$unlock"
check "short image: rc 1" [ "$rc" -eq 1 ]
check "short image: untouched" untouched

reset
run "$t/img" SSH_ORIGINAL_COMMAND=upgrade sh "$unlock"
check "upgrade mode: rc 0" [ "$rc" -eq 0 ]
check "upgrade mode: boot.conf" cmp -s "$t/boot.conf" "$t/want-upgrade"

reset
run "$t/img" sh "$unlock" upgrade
check "upgrade argument: boot.conf" cmp -s "$t/boot.conf" "$t/want-upgrade"

reset
run "$t/img" SSH_ORIGINAL_COMMAND='rm -rf /' sh "$unlock"
check "bad mode: rc 2" [ "$rc" -eq 2 ]
check "bad mode: untouched" untouched

reset
rm "$t/hash"
run "$t/img" sh "$unlock"
check "no hash file: rc 1" [ "$rc" -eq 1 ]
check "no hash file: untouched" untouched

printf 'unlock: %d passed, %d failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
