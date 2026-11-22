#!/bin/sh
# Only one layer of a host runs at a time, so patch.yml always finds one of
# them down. That layer has to be skipped with a line that says why, not
# reported as an unreachable host. Both layers point at a closed port here.
# Run from the repository root.
set -eu

d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cat >"$d/hosts.yml" <<'EOF'
all:
  hosts:
    t-outer: { ansible_host: 127.0.0.1, ansible_port: 1 }
    t: { ansible_host: 127.0.0.1, ansible_port: 1 }
EOF

fail() {
	printf 'FAIL: %s\n%s\n' "$1" "$2" >&2
	exit 1
}

out=$(ansible-playbook -i "$d/hosts.yml" -e target_host=t playbooks/patch.yml 2>&1) ||
	fail "patch.yml failed with both layers down" "$out"
case $out in
*UNREACHABLE*) fail "a layer that is down was reported unreachable" "$out" ;;
esac
case $out in
*"t-outer is not running"*"t is not running"*) echo "ok: a layer that is down is skipped with a reason" ;;
*) fail "no skip message for the layer that is down" "$out" ;;
esac
