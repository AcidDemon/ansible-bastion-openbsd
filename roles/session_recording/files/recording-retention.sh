#!/bin/sh
# recording-retention <days>: deletes recordings older than <days> days, but
# only those epitropos-forward has shipped, i.e. whose head-log line is at or
# before the one its cursor (last_shipped.hash, a manifest hash) names. The
# cursor comes on stdin because only _epitropos-forward can read it. Without
# a cursor nothing is deleted: forward stops at a missing recording, and the
# collector would never get it.
set -eu

days=$1
root=${RECORDING_ROOT:-/var/log/ssh-sessions}
log=${HEAD_LOG:-/var/lib/katagrapho/head.hash.log}

say() {
	logger -p daemon.notice -t recording-retention "$1"
}

cursor=
IFS= read -r cursor || :
case $cursor in
'' | *[!0-9a-f]*)
	say "no forward cursor, nothing deleted"
	exit 0
	;;
esac
if [ ! -r "$log" ] || ! awk -v c="$cursor" '$5 == c { f = 1 } END { exit !f }' "$log"; then
	say "forward cursor not in $log, nothing deleted"
	exit 0
fi

# Recordings are <user>/<session>.part<N><suffix>; the last .part<N>. in the
# name is the one katagrapho added.
n=0
set -f
IFS='
'
for f in $(find "$root" -mindepth 2 -maxdepth 2 -type f \( -name '*.age' -o -name '*.cast' \) \
	-mtime +"$days" | awk -v c="$cursor" -v headlog="$log" -v root="$root/" '
	FILENAME == headlog {
		if (!done && NF >= 5) shipped[$2 "/" $3 ".part" $4 "."] = 1
		if ($5 == c) done = 1
		next
	}
	index($0, root) == 1 {
		rel = substr($0, length(root) + 1)
		if (match(rel, /^[^\/]+\/.*\.part[0-9]+\./) && (substr(rel, 1, RLENGTH) in shipped))
			print
	}' "$log" -); do
	rm -f -- "$f"
	n=$((n + 1))
done
say "deleted $n shipped recordings older than $days days"
