#!/bin/sh
# Ansible runs tasks without a terminal, so age cannot ask for a YubiKey PIN
# there. A passphrase-protected identity asks the same way. Plain age has to
# fail under Ansible, bin/age-tty has to read the passphrase from the
# terminal ansible-playbook runs in. script(1) gives Ansible that terminal
# and types the passphrase into it. Run from the repository root.
set -eu

d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT

age-keygen -o "$d/id.txt" 2>/dev/null
printf 'pw\npw\n' | script -qec "age -p -o $d/id.age $d/id.txt" /dev/null >/dev/null
echo payload | age -r "$(age-keygen -y "$d/id.txt")" -o "$d/payload.age"
rm "$d/id.txt"

# $1: the age command, run as an Ansible task.
task() {
	printf 'pw\n' | script -qec "ansible localhost -i localhost, -c local \
		-m ansible.builtin.shell -a '$1 -d -i $d/id.age $d/payload.age'" /dev/null 2>&1
}

fail() {
	printf 'FAIL: %s\n%s\n' "$1" "$2" >&2
	exit 1
}

out=$(task age) || true
case $out in
*"standard input is not a terminal"*) echo "ok: plain age has no terminal under Ansible" ;;
*) fail "plain age under Ansible did not hit the missing terminal" "$out" ;;
esac

out=$(task "$PWD/bin/age-tty") || true
case $out in
*CHANGED*payload* | *SUCCESS*payload*) echo "ok: bin/age-tty reads the passphrase from the terminal" ;;
*) fail "bin/age-tty under Ansible did not decrypt" "$out" ;;
esac
# age writes its prompt to the same terminal it reads from; without the
# prompt the operator sees a task that hangs.
case $out in
*"Enter passphrase"*) echo "ok: the prompt shows on the terminal" ;;
*) fail "bin/age-tty did not show the prompt" "$out" ;;
esac
