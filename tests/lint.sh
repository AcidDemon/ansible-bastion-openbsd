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

# Scripts that run on OpenBSD are POSIX sh; bin/ runs on the controller and
# names its own shell.
shell_files=$(existing files/*/*.sh roles/*/files/*.sh tests/*.sh tests/unit/*.sh scripts/*.sh)
controller_files=$(existing bin/*)
if [ -n "$shell_files$controller_files" ]; then
	step shellcheck
	# shellcheck disable=SC2086
	[ -z "$shell_files" ] || shellcheck -s sh $shell_files || fail shellcheck
	# shellcheck disable=SC2086
	[ -z "$controller_files" ] || shellcheck $controller_files || fail shellcheck
fi

playbooks=$(existing playbooks/*.yml tests/*.yml)
if [ -n "$playbooks" ]; then
	step syntax-check
	for p in $playbooks; do
		ansible-playbook --syntax-check "$p" >/dev/null || fail "syntax-check $p"
	done
fi

step recording-retention
sh tests/test-recording-retention.sh || fail recording-retention

step finished
