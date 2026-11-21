#!/bin/sh
# Build the lab builder box (stock OpenBSD 8.0) and register it with Vagrant.
set -eu

repo=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
work="$repo/.packer/box-builder"
box="$repo/.packer/builder.box"

cd "$repo/packer"
packer init builder.pkr.hcl
rm -rf "$repo/.packer/builder"
packer build builder.pkr.hcl

rm -rf "$work"
mkdir -p "$work"
mv "$repo/.packer/builder/builder.qcow2" "$work/box.img"
printf '%s\n' '{"provider":"libvirt","format":"qcow2","virtual_size":12}' >"$work/metadata.json"
cat >"$work/Vagrantfile" <<'RUBY'
Vagrant.configure("2") do |config|
  config.vm.provider :libvirt do |libvirt|
    libvirt.driver = "kvm"
  end
end
RUBY
tar -czf "$box" -C "$work" metadata.json Vagrantfile box.img
rm -rf "$work"
vagrant box add --force --name bastion-builder-8.0 "$box"
