#!/bin/sh
# recording-retention deletes old recordings only up to epitropos-forward's
# cursor, and nothing at all without one. Run from the repository root.
set -eu
export LC_ALL=C

script=$PWD/roles/session_recording/files/recording-retention.sh
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
mkdir -p "$d/bin" "$d/rec/alice"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"%s/logged"\n' "$d" >"$d/bin/logger"
chmod +x "$d/bin/logger"

h0=$(printf '%064d' 0 | tr 0 a)
h1=$(printf '%064d' 0 | tr 0 b)
h2=$(printf '%064d' 0 | tr 0 c)
cat >"$d/head.hash.log" <<EOF
t alice s1 0 $h0 x y z
t alice s1 1 $h1 x y z
t alice s2 0 $h2 x y z
EOF
for f in s1.part0.cast.age s1.part1.cast.age s2.part0.cast.age s1.part0.cast.age.manifest.json; do
	touch -t 202001010000 "$d/rec/alice/$f"
done
touch "$d/rec/alice/s1.part10.cast.age"

run() {
	printf '%s' "$1" | PATH="$d/bin:$PATH" RECORDING_ROOT="$d/rec" HEAD_LOG="$d/head.hash.log" \
		sh "$script" 90
}

fail() {
	printf 'FAIL: %s\n' "$1" >&2
	exit 1
}

left() {
	(cd "$d/rec/alice" && echo *)
}

run ""
[ "$(left)" = "s1.part0.cast.age s1.part0.cast.age.manifest.json s1.part1.cast.age s1.part10.cast.age s2.part0.cast.age" ] ||
	fail "deleted without a cursor: $(left)"
run "$(printf '%064d' 0 | tr 0 d)"
[ "$(left)" = "s1.part0.cast.age s1.part0.cast.age.manifest.json s1.part1.cast.age s1.part10.cast.age s2.part0.cast.age" ] ||
	fail "deleted with an unknown cursor: $(left)"
run "$h1"
[ "$(left)" = "s1.part0.cast.age.manifest.json s1.part10.cast.age s2.part0.cast.age" ] ||
	fail "wrong files after cursor $h1: $(left)"
grep -q "deleted 2 " "$d/logged" || fail "no log line: $(cat "$d/logged")"
echo "ok: retention keeps what epitropos-forward has not shipped"
