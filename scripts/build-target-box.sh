#!/bin/sh
# Turn a built miniroot into the lab target box: booting it runs the same
# unattended outer install the Hetzner server runs after the rescue dd.
# Usage: scripts/build-target-box.sh [host]   (default: lab)
set -eu

repo=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
host=${1:-lab}
img="$repo/.packer/$host-miniroot80.img"
work="$repo/.packer/box-target"
box="$repo/.packer/target.box"

[ -f "$img" ] || {
	echo "no $img, run playbooks/build_miniroot.yml -e target_host=$host first" >&2
	exit 1
}

rm -rf "$work"
mkdir -p "$work"
qemu-img convert -f raw -O qcow2 "$img" "$work/box.img"
qemu-img resize -q "$work/box.img" 20G
printf '%s\n' '{"provider":"libvirt","format":"qcow2","virtual_size":20}' >"$work/metadata.json"
cat >"$work/Vagrantfile" <<'RUBY'
Vagrant.configure("2") do |config|
  config.vm.provider :libvirt do |libvirt|
    libvirt.driver = "kvm"
  end
end
RUBY
tar -czf "$box" -C "$work" metadata.json Vagrantfile box.img
rm -rf "$work"
vagrant box add --force --name bastion-target "$box"

# A fresh install has fresh host keys.
ssh-keygen -R 192.168.57.20 -f "$repo/.ansible/known_hosts" >/dev/null 2>&1 || true
ssh-keygen -R '[192.168.57.20]:2222' -f "$repo/.ansible/known_hosts" >/dev/null 2>&1 || true
ssh-keygen -R 192.168.57.20 -f "$repo/.ansible/known_hosts.bootstrap" >/dev/null 2>&1 || true
