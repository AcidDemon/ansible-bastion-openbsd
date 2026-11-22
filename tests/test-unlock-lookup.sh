#!/bin/sh
# bin/unlock on the controller, without a lab. It looks up the outer host
# with ad-hoc ansible; that lookup only needs the address and port, so it
# must not run vars plugins that decrypt secrets (no terminal for a PIN
# under Ansible), and when it fails it must say why instead of exiting
# silently. Then age has to finish before ssh starts. Run from the
# repository root.
set -eu

repo=$PWD
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
mkdir -p "$d/inventory" "$d/vars_plugins" "$d/keys"

# Stands in for community.sops: any lookup that loads it fails.
cat >"$d/vars_plugins/secrets.py" <<'EOF'
from ansible.errors import AnsibleError
from ansible.plugins.vars import BaseVarsPlugin


class VarsModule(BaseVarsPlugin):
    REQUIRES_ENABLED = True

    def get_vars(self, loader, path, entities, cache=True):
        raise AnsibleError("secrets plugin ran: it would ask for a PIN")
EOF
cat >"$d/ansible.cfg" <<'EOF'
[defaults]
inventory = inventory
vars_plugins = vars_plugins
vars_plugins_enabled = host_group_vars,secrets
EOF
# Port 1 on loopback refuses at once, so a working lookup ends in
# "is not answering".
cat >"$d/inventory/hosts.yml" <<'EOF'
all:
  hosts:
    good-outer: { ansible_host: 127.0.0.1, ansible_port: 1 }
    bad-outer: { ansible_host: "{{ no_such_variable }}", ansible_port: 1 }
EOF
touch "$d/keys/good-keydisk.age" "$d/keys/bad-keydisk.age" "$d/keys/identity"

unlock() {
	(cd "$d" && env ANSIBLE_CONFIG="$d/ansible.cfg" BASTION_KEYDISK_DIR="$d/keys" \
		BASTION_AGE_IDENTITY="$d/keys/identity" BASTION_UNLOCK_KEY="$d/keys/unlock" \
		"$repo/bin/unlock" "$1" 2>&1)
}

fail() {
	printf 'FAIL: %s\n%s\n' "$1" "$2" >&2
	exit 1
}

out=$(unlock good) && fail "unlock of a closed port succeeded" "$out"
case $out in
*"is not answering"*) echo "ok: the lookup runs no secrets plugin" ;;
*) fail "the lookup did not get the address" "$out" ;;
esac

out=$(unlock bad) && fail "unlock with a broken inventory succeeded" "$out"
case $out in
*"cannot look up bad-outer"*no_such_variable*) echo "ok: a failed lookup says why" ;;
*) fail "a failed lookup gave no reason" "$out" ;;
esac

# Under a playbook the outer host comes from BASTION_OUTER_TARGET: a nested
# ansible may run on another Python than the playbook's (Nix wrappers put
# their own ansible-core first in PATH) and fail to load the inventory.
mkdir "$d/noansible"
printf '#!/bin/sh\necho "nested ansible ran" >&2\nexit 1\n' >"$d/noansible/ansible"
chmod 755 "$d/noansible/ansible"
touch "$d/keys/elsewhere-keydisk.age"
out=$(BASTION_OUTER_TARGET="127.0.0.1 1 $d/.ansible/known_hosts" PATH="$d/noansible:$PATH" \
	unlock elsewhere) && fail "unlock of a closed port succeeded" "$out"
case $out in
*"is not answering"*) echo "ok: BASTION_OUTER_TARGET replaces the inventory lookup" ;;
*) fail "BASTION_OUTER_TARGET was not used" "$out" ;;
esac

# The age identity and the unlock key can sit on one YubiKey, which fails
# when age and ssh use it at once: ssh must start only after age is done,
# and get the keydisk byte for byte. Fake age and ssh record the order.
mkdir "$d/fake"
cat >"$d/fake/age" <<'EOF'
#!/bin/sh
sleep 1
[ ! -e "$D/ssh.started" ] || touch "$D/overlap"
printf 'key\000disk\377'
EOF
cat >"$d/fake/ssh" <<'EOF'
#!/bin/sh
touch "$D/ssh.started"
cat >"$D/received"
echo "unlock: keydisk accepted" >&2
EOF
chmod 755 "$d/fake/age" "$d/fake/ssh"
printf 'key\000disk\377' >"$d/expected"
python3 -c 'import socket, sys, time
s = socket.socket(); s.bind(("127.0.0.1", 0)); s.listen()
print(s.getsockname()[1], flush=True); time.sleep(60)' >"$d/port" &
listener=$!
while [ ! -s "$d/port" ]; do sleep 0.1; done
echo "    open-outer: { ansible_host: 127.0.0.1, ansible_port: $(cat "$d/port") }" >>"$d/inventory/hosts.yml"
touch "$d/keys/open-keydisk.age"
out=$(D=$d PATH="$d/fake:$PATH" unlock open) || true
kill "$listener"
[ ! -e "$d/overlap" ] || fail "ssh started while age was still decrypting" "$out"
cmp -s "$d/expected" "$d/received" || fail "ssh did not get the keydisk unchanged" "$out"
case $out in
*"booting the inner system"*) echo "ok: age finishes before ssh starts, the keydisk arrives unchanged" ;;
*) fail "unlock did not finish" "$out" ;;
esac
