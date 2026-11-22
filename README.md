# ansible-bastion-openbsd

![Ansible](https://img.shields.io/badge/Ansible-2.21-EE0000?logo=ansible&logoColor=white)
![OpenBSD](https://img.shields.io/badge/OpenBSD-8.0-F2CA30?logo=openbsd&logoColor=black)
![Hetzner Cloud](https://img.shields.io/badge/Hetzner-Cloud-D50C2D?logo=hetzner&logoColor=white)

[![License: MIT](https://img.shields.io/github/license/AcidDemon/ansible-bastion-openbsd?color=blue)](LICENSE)

Puts an OpenBSD 8.0 bastion on a Hetzner Cloud server with its disk encrypted and no
console needed to unlock it. A small unencrypted outer system boots on its own and runs
sshd on port 2222. The real system lives on a softraid CRYPTO volume next to it and is
unlocked from the admin's machine, where the volume's keydisk is kept age-encrypted to a
YubiKey.

| Partition | Holds |
|---|---|
| `sd0a` | outer system: stock sets, sshd on 2222 for root with the first `admin_pubkey` line and the `unlock` forced-command key, pf, no Python |
| `sd0d` | keydisk, zeroed except while an unlock boots the inner system |
| `sd0e` | CRYPTO chunk of the inner volume (`sr0` to the boot loader) with its own kernel |

Every boot lands in the outer system. `bin/unlock` decrypts the keydisk on the controller
and pipes it to the outer system, which writes it to `sd0d`, points `/etc/boot.conf` at
`sr0a:/bsd` and reboots. The boot loader finds the keydisk and boots the inner kernel. From
`/etc/rc.securelevel`, after `netstart` and before sshd, the inner system resets the outer
`boot.conf`, then zeroes the keydisk. The plaintext keydisk only ever exists in that pipe and
on `sd0d` during that window.

Provisioning needs no console either: the Hetzner rescue system writes a stock miniroot
with an `auto_install.conf` and disklabel template embedded in its ramdisk, the stock
installer builds the outer system, and the inner one is built from there.

## Controller

`ansible` with the `hetzner.hcloud` and `community.sops` collections, `age` (and
`age-plugin-yubikey` for a YubiKey identity), `bash`. The lab also needs `vagrant` with
`vagrant-libvirt`, `packer`, `qemu-img` and `virsh`.

    direnv allow   # or: export ANSIBLE_CONFIG=$PWD/ansible.cfg; unset ANSIBLE_SSH_ARGS
    ansible-galaxy collection install -r requirements.yml

`.envrc` unsets `ANSIBLE_SSH_ARGS`, which would otherwise replace `ssh_args` from
`ansible.cfg`. Connection options that matter (`-F /dev/null`, the repo's own
`.ansible/known_hosts`) are inventory vars, so they hold either way.

Put these in `.envrc.local`, which git ignores:

| Variable | Used by | Value |
|---|---|---|
| `BASTION_KEYDISK_DIR` | `enroll.yml`, `bin/unlock` | directory for `<host>-keydisk.age`, outside this repo |
| `BASTION_AGE_IDENTITY` | `enroll.yml`, `bin/unlock` | age identity that decrypts the keydisk file (YubiKey stub or key file) |
| `BASTION_UNLOCK_KEY` | `bin/unlock`, darcy inventory | private SSH key the outer system only accepts for `unlock` |
| `HCLOUD_TOKEN` | `provision.yml`, `inventory/hcloud.yml` | Hetzner Cloud API token |
| `ANSIBLE_INVENTORY` | everything | `inventory/hosts.yml,inventory/hcloud.yml` for real hosts; unset for the lab |

The keydisk file is the only key to an inner system. Keep it out of this public repo,
`enroll.yml` refuses to write it here, and give it an off-site copy. It is encrypted to every
entry in `keydisk_age_recipients`, so a backup identity can stand in for a lost YubiKey.

## Lab

Two libvirt machines. `builder` is a stock OpenBSD 8.0 box from the install ISO with a
scratch disk `sd1`; it builds the miniroot and runs the script-level tests. `target` boots
the custom miniroot from its disk, which is exactly what a Hetzner server does after the
rescue `dd`.

    scripts/build-builder-box.sh && vagrant up builder
    ansible-playbook playbooks/build-miniroot.yml -e target_host=lab
    scripts/build-target-box.sh lab && vagrant up target
    ansible-playbook playbooks/outer-finalize.yml -l lab-outer
    ansible-playbook playbooks/build-inner.yml -l lab-outer
    ansible-playbook playbooks/enroll.yml -l lab-outer

The lab uses throwaway keys in `.vagrant/` (`lab_ed25519`, `lab_unlock_ed25519`,
`lab-age.key`) and `BASTION_KEYDISK_DIR=$HOME/.cache/ansible-bastion-openbsd/lab-keys`.

| Test | Needs | Checks |
|---|---|---|
| `tests/test-lab-chain.yml` | fresh target | `provision.yml`'s tail in one run: finalize, build, enroll |
| `tests/test-unit-unlock.yml` | builder | `unlock` writes and verifies the keydisk, refuses wrong, short and unknown input |
| `tests/test-unit-keydisk-wipe.yml` | builder | the wipe hook resets `boot.conf` before zeroing, keeps the keydisk if it cannot |
| `tests/test-build-inner.yml` | builder | inner build, refusal on a second run, signature failure leaves the disk alone, reprovision makes a new key |
| `tests/test-miniroot.yml` | builder | every response-file key is a question the installer asks |
| `tests/test-outer.yml` | target, locked | no Python, no `comp`, pf on, unlock key only runs `unlock` |
| `tests/test-enroll-failure.yml` | fresh target | a failed first unlock does not leave the inner volume attached |
| `tests/test-unlock.yml` | enrolled target | cold boot, outer `syspatch`, re-enrolling refused, unknown host key refused, wrong image, wrong identity, unlocked host, reboot back to outer |
| `tests/test-upgrade.yml` | unlocked target | forced `sysupgrade` through `unlock --upgrade`, then `syspatch` |
| `tests/test-wipe-guard.yml`, `tests/test-rescue-disk-check.yml`, `tests/test-enroll-preflight.yml` | controller | provisioning guards |

`sh tests/lint.sh` runs yamllint, ansible-lint, shellcheck and a syntax check of every
playbook.

## Provisioning a server

Darcy's inventory lives in `inventory/hosts.yml` and `inventory/host_vars/darcy-outer/`.
The server (`hcloud_server`, labelled `role=bastion`) is created in the location and with
the server type of `hcloud_reference_server`, the NixOS darcy it replaces, so that server's
Primary IPs can move over later. Create `inventory/host_vars/darcy-outer/secrets.sops.yml`
with `admin_password_hash` (an `encrypt(1)` bcrypt hash) and encrypt it with sops.

    ansible-playbook playbooks/build-miniroot.yml -e target_host=darcy   # needs the lab builder
    ansible-playbook playbooks/provision.yml -e target_host=darcy

`provision.yml` boots the rescue system, refuses to go on unless it sees exactly one disk
(`sda`), writes the miniroot and reads it back, waits for the unattended install, then
runs `outer-finalize.yml`, `build-inner.yml`, `enroll.yml` and `patch.yml` against darcy
only. An existing server is reused, never deleted, but its disk is overwritten; that needs
`-e wipe_confirm=darcy-outer`. It refuses to start while `<host>-keydisk.age` exists in
`BASTION_KEYDISK_DIR`: move the old file away yourself before reprovisioning, so a new
enrollment can never sit next to a key you still need. Add `-K` for the inner `doas`
password the final patch play needs.

## Unlocking

    bin/unlock darcy

The outer system answers on port 2222 only while darcy is locked. `bin/unlock` says so
when it does not, and changes nothing. It only sends the keydisk to a host key already in
`.ansible/known_hosts` (`StrictHostKeyChecking=yes`); provisioning records it when
`build-inner.yml` first connects on 2222. A failed unlock (wrong image, unreadable identity)
leaves `/etc/boot.conf` alone and the keydisk zeroed.

## Patches and upgrades

`playbooks/patch.yml` runs `syspatch` on whichever layer is up. Patch the outer system
while darcy is locked, before unlocking. It first waits for the kernel relink that rc(8)
starts in the background after sshd, because a second relink running alongside it fails.

`playbooks/upgrade-inner.yml` runs `sysupgrade -n` on the inner system, reboots into the
outer system and unlocks with `bin/unlock --upgrade`. That writes a `boot.conf` with two
lines: `boot sr0a:/bsd.upgrade`, which runs the upgrade, and `boot sr0a:/bsd`, which the
loader falls through to once the installer has removed `/bsd.upgrade`. The outer system is
upgraded with a plain `sysupgrade` while it is up.

## Rules that keep it bootable

Never run `bioctl -d` on the inner volume. It writes `BIOC_SCNOAUTOASSEMBLE` into the
volume's metadata (`sr_ioctl_deleteraid`), after which the kernel never assembles it at
boot again and the inner kernel panics with `root device ... not found`. `build-inner.sh`
leaves the volume attached for that reason; the enrollment unlock reboots it away, and
`enroll.yml` reboots the outer system itself if that unlock fails.

The inner `/dev` has no nodes for the chunk disk, because nodes for it on the volume's own
filesystem keep that filesystem busy so it cannot be unmounted at build time. `/outer` is
`noauto` in the inner fstab, and the wipe hook creates the nodes, runs `fsck -p` and mounts
`/outer` itself.

If the inner system dies after the loader has booted it but before the wipe hook runs, the
keydisk stays on disk and the next boot goes straight back into the inner system until a
boot gets that far.

## Recovery

A `boot.conf` that names `sr0a` while the keydisk is zeroed needs nothing. The loader
cannot unlock a keydisk volume without its keydisk, does not ask for a passphrase, and
boots the outer system instead (checked in the lab).

An inner system that stops booting while the keydisk is still on disk is the one case that
needs hands. Every boot goes back into it. Boot the Hetzner rescue system and zero the
keydisk partition; the next boot lands in the outer system. Disklabel offsets are absolute
sectors on the disk, so with the `d` line from `disklabel sd0`:

    dd if=/dev/zero of=/dev/sda bs=512 seek=<offset of d> count=<size of d> conv=fsync

Keep a copy of `disklabel sd0` next to the keydisk file after enrollment for this.

To repair the inner system from the outer one, write the keydisk with the admin key (the
unlock key would reboot straight into the inner system), attach the volume, fix it, clear
the keydisk and reboot:

    age -d -i "$BASTION_AGE_IDENTITY" "$BASTION_KEYDISK_DIR/darcy-keydisk.age" |
      ssh -p 2222 root@<address> 'dd of=/dev/rsd0d obs=64k'
    # on the outer system
    bioctl -c C -k sd0d -l sd0e softraid0     # fsck and mount its partitions, repair
    dd if=/dev/zero of=/dev/rsd0d bs=512 count=<size of d>
    reboot                                    # never bioctl -d

## Layout

    bin/unlock                  controller side of an unlock
    files/outer/unlock.sh       forced command on the outer system
    files/inner/keydisk-wipe.sh inner boot hook
    files/install/              build-inner.sh and the inner disklabel template
    playbooks/                  build-miniroot, provision, outer-finalize, build-inner,
                                enroll, patch, upgrade-inner
    packer/, Vagrantfile        lab
    tests/                      see the table above
