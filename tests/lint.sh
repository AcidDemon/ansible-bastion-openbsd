#!/bin/sh
# Static checks for the whole repo. Run from the repository root.
set -eu

step() {
	printf '==> %s\n' "$1"
}

fail() {
	printf 'lint failed: %s\n' "$1" >&2
	exit 1
}

# Expand a glob and print only the paths that exist.
existing() {
	for f in "$@"; do
		[ -e "$f" ] && printf '%s\n' "$f"
	done
	return 0
}

step yamllint
yamllint . || fail yamllint

step ansible-lint
PYTHONWARNINGS=ignore ansible-lint -q || fail ansible-lint

shell_files=$(existing files/*/*.sh bin/* tests/*.sh tests/unit/*.sh scripts/*.sh)
if [ -n "$shell_files" ]; then
	step shellcheck
	# shellcheck disable=SC2086
	shellcheck -s sh $shell_files || fail shellcheck
fi

playbooks=$(existing playbooks/*.yml tests/*.yml)
if [ -n "$playbooks" ]; then
	step syntax-check
	for p in $playbooks; do
		ansible-playbook --syntax-check "$p" >/dev/null || fail "syntax-check $p"
	done
fi

step finished
