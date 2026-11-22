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
`age-plugin-yubikey` for a YubiKey identity), `bash`. `hetzner.hcloud` needs
`python-dateutil` and `requests` in Ansible's own Python. The lab also needs `vagrant`
with `vagrant-libvirt`, `packer`, `qemu-img` and `virsh`.

    direnv allow   # or: export ANSIBLE_CONFIG=$PWD/ansible.cfg; unset ANSIBLE_SSH_ARGS
    ansible-galaxy collection install -r requirements.yml

`.envrc` unsets `ANSIBLE_SSH_ARGS`, which would otherwise replace `ssh_args` from
`ansible.cfg`. The connection options that matter (`-F /dev/null`, the deployment's own
`.ansible/known_hosts`) are variables in the `settings` role, so they hold either way.

Enrollment, unlocking and provisioning read these from the environment. Put them in
`.envrc.local`, which git ignores:

| Variable | Used by | Value |
|---|---|---|
| `BASTION_KEYDISK_DIR` | `enroll`, `bin/unlock` | directory for `<host>-keydisk.age`, outside the deploy directory |
| `BASTION_AGE_IDENTITY` | `enroll`, `bin/unlock` | age identity that decrypts the keydisk file (YubiKey stub or key file) |
| `BASTION_UNLOCK_KEY` | `bin/unlock`, the inventory's `unlock_pubkey` | private SSH key the outer system only accepts for `unlock` |
| `HCLOUD_TOKEN` | `provision`, the hcloud inventory | Hetzner Cloud API token |

The keydisk file is the only key to an inner system. Keep it out of every repo
(`enroll` refuses to write it inside the deploy directory) and give it an off-site copy.
It is encrypted to every entry in `keydisk_age_recipients`, so a backup identity can
stand in for a lost YubiKey.

## Lab

Two libvirt machines. `builder` is a stock OpenBSD 8.0 box from the install ISO with a
scratch disk `sd1`; it builds the miniroot and runs the script-level tests. `target` boots
the custom miniroot from its disk, which is exactly what a Hetzner server does after the
rescue `dd`.

    scripts/build-builder-box.sh && vagrant up builder
    ansible-playbook playbooks/build_miniroot.yml -e target_host=lab
    scripts/build-target-box.sh lab && vagrant up target
    ansible-playbook playbooks/outer_finalize.yml -l lab-outer
    ansible-playbook playbooks/build_inner.yml -l lab-outer
    ansible-playbook playbooks/enroll.yml -l lab-outer

The checkout is the lab's deploy directory: `inventory/lab.yml` is its inventory, and
`.ansible/` and `.packer/` hold its state.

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
| `tests/test-inner.yml` | unlocked target | inner pf lets SSH in and only the allowlist out, DNS stays fixed, a ruleset that locks SSH out is rolled back, a saved Tailscale state is written once |
| `tests/test-step-ca.yml` | unlocked target | step-ca with a throwaway CA: runs, secrets `_step-ca`-only, `/health` over pf's public port, `/ssh/roots` serves the SSH key, a second run changes nothing |
| `tests/test-tang.yml` | builder, unlocked target | `build_tang` packages install, `tangd` runs as `_tang` on 0400 keys, the advertisement is signed by the given key, a key exchange matches `jose`, 7654 is closed outside the tailnet, a second run changes nothing |
| `tests/test-wipe-guard.yml`, `tests/test-rescue-disk-check.yml`, `tests/test-enroll-preflight.yml` | controller | provisioning guards, enrollment preflight |
| `sh tests/test-age-tty.sh` | controller | a passphrase identity fails with plain age under Ansible and decrypts through `bin/age-tty` |
| `sh tests/test-unlock-lookup.sh` | controller | `bin/unlock` finds the outer host without running a secrets vars plugin, says why when it cannot, takes it from `BASTION_OUTER_TARGET` under a playbook, and starts ssh only after age is done |
| `sh tests/test-patch-skip.sh` | controller | `patch` skips the layer that is not running with a reason instead of an unreachable error |

`sh tests/lint.sh` runs yamllint, ansible-lint, shellcheck and a syntax check of every
playbook.

## Deploying

This repo is the Ansible collection `acidnetworks.bastion_openbsd`. Real hosts live in a
deploy directory of their own, usually in a private repo, which pins the collection and
holds the inventory and the secrets:

    ansible.cfg                 inventory = inventory, collections_path = collections
    requirements.yml            this collection, pinned to a tag
    inventory/
      hosts.yml                 <host>-outer in outer, <host> in inner, a builder
      hcloud.yml                plugin: hetzner.hcloud.hcloud, label_selector: role=bastion
      group_vars/all/           keydisk_age_recipients
      host_vars/<host>-outer/   server and install settings, secrets.sops.yml
    .sops.yaml

    # requirements.yml
    collections:
      - name: git+https://github.com/AcidDemon/ansible-bastion-openbsd.git
        type: git
        version: v0.1.0

`ansible.cfg` needs `vars_plugins_enabled = host_group_vars,community.sops.sops` for the
SOPS files and the same `[ssh_connection]` settings as this repo's. Pinned host keys and
rendered scripts go to `.ansible/` in the deploy directory, built images to `.packer/`.

Each server is two inventory hosts with the same address: `<host>-outer` (port 2222, root)
and `<host>` (port 22, the admin user, `ansible_become_method: doas`). Write both ports as
plain numbers. `bin/unlock` looks them up with ad-hoc `ansible`, which does not load role
defaults. The outer host carries:

| Variable | Value |
|---|---|
| `hcloud_server` | the Hetzner Cloud server to install on. Create it in the console first: `provision` never creates or resizes a server, and stops if this one does not exist. Give it the label your `hcloud.yml` selects on |
| `hcloud_ssh_key` | Hetzner SSH key for the rescue system; `bastion-rescue` is uploaded from the first `admin_pubkey` line |
| `inner_hostname`, `admin_user` | the inner system's hostname and admin login |
| `dns_domain` | domain of both systems' hostname, e.g. `example.org`; without it the installer picks `my.domain` |
| `admin_pubkey` | admin keys for the inner system; only the first line reaches the outer root |
| `admin_password_hash` | `encrypt(1)` bcrypt hash of the admin password that `doas` asks for, in `secrets.sops.yml` |
| `unlock_pubkey` | public half of `BASTION_UNLOCK_KEY` |
| `install_interfaces` | interfaces for the installer, e.g. `{ name: vio0, ipv4: autoconf }` |

Everything else (release, ports, sizes) has a default in `roles/settings/defaults/main.yml`
that the inventory can override. `build_miniroot` runs on the `builder` group, an OpenBSD
machine for `rdsetroot` and `signify`; the lab builder VM will do. From the deploy
directory:

    ansible-galaxy collection install -r requirements.yml
    ansible-playbook acidnetworks.bastion_openbsd.build_miniroot -e target_host=<host>
    ansible-playbook acidnetworks.bastion_openbsd.provision -e target_host=<host> \
      -e wipe_confirm=<host>-outer -K

`provision` boots the rescue system, refuses to go on unless it sees exactly one disk
(`sda`), writes the miniroot and reads it back, waits for the unattended install, then
runs `outer_finalize`, `build_inner`, `enroll` and `patch` against that host only. The
server has to exist already, and its disk is overwritten, hence `wipe_confirm`. It refuses to start while `<host>-keydisk.age` exists in
`BASTION_KEYDISK_DIR`: move the old file away yourself before reprovisioning, so a new
enrollment can never sit next to a key you still need. `-K` asks for the inner `doas`
password the final patch play needs.

## Unlocking

    collections/ansible_collections/acidnetworks/bastion_openbsd/bin/unlock <host>

Run it from the deploy directory, where `ansible.cfg` finds the inventory. The outer
system answers on port 2222 only while the host is locked. `bin/unlock` says so when it
does not, and changes nothing. It only sends the keydisk to a host key already in the
deploy directory's `.ansible/known_hosts` (`StrictHostKeyChecking=yes`); provisioning
records it when `build_inner` first connects on 2222. A failed unlock (wrong image, unreadable identity)
leaves `/etc/boot.conf` alone and the keydisk zeroed.

A YubiKey identity asks for its PIN, and a touch, on the terminal `ansible-playbook` runs
in, also when `enroll` or `upgrade_inner` call `bin/unlock`. Ansible gives its tasks no
terminal, so `bin/age-tty` hands age the one the playbook was started from. `bin/unlock`
decrypts completely before ssh starts, so the age identity and a FIDO2 unlock key can
share one YubiKey: they cannot use it at the same time.

## Patches and upgrades

`patch` runs `syspatch` on whichever layer is up. Patch the outer system
while the host is locked, before unlocking. It first waits for the kernel relink that rc(8)
starts in the background after sshd, because a second relink running alongside it fails.

`upgrade_inner` runs `sysupgrade -n` on the inner system, reboots into the
outer system and unlocks with `bin/unlock --upgrade`. That writes a `boot.conf` with two
lines: `boot sr0a:/bsd.upgrade`, which runs the upgrade, and `boot sr0a:/bsd`, which the
loader falls through to once the installer has removed `/bsd.upgrade`. The outer system is
upgraded with a plain `sysupgrade` while it is up.

## Inner system network

    ansible-playbook acidnetworks.bastion_openbsd.inner -e target_host=<host> -K

Run it while the host is unlocked. Role `inner_pf` writes the inner system's pf ruleset
and fixes DNS on the servers it allows; role `tailscale` installs Tailscale and starts it.

pf lets in the TCP ports in `inner_pf_public_tcp` (default 22, rate-limited like the
outer system's SSH port), `inner_pf_tailnet_tcp` from the tailnet only, Tailscale's UDP
port and ICMP. Out it lets only DHCP, IPv6 neighbour discovery, DNS to
`inner_pf_dns_servers` and MagicDNS, NTP, HTTPS, Tailscale's UDP port, SSH to
`inner_pf_ssh_destinations`, STUN to `inner_pf_stun_destinations` and ping to
`inner_pf_icmp_destinations`; blocked packets go to pflog. `resolvd` is switched off and
`/etc/resolv.conf` lists the first three DNS servers.

A changed ruleset is loaded with the old one queued to come back after
`inner_pf_rollback_seconds` (90). It is kept only once a new connection to the SSH port
Ansible uses gets through; otherwise the run stops and the old ruleset returns by itself.

`tailscale_state`, a saved `tailscaled.state` (from SOPS, say), is written to
`/var/db/tailscale` only where there is no state yet, so a rebuilt host comes back as the
same node with the same address. With `tailscale_expected_ipv4` set the run checks that
address and says what to do when the node needs a new login.

## Certificate authority

With `step_ca_root_crt` in the inventory, `inner` also runs step-ca (role `step_ca`, the
OpenBSD package: user `_step-ca`, `/var/step-ca`). It serves TLS for `step_ca_dns_names`
from the X.509 intermediate, signs SSH user and host certificates with `step_ca_ssh_key`,
and has one OIDC provisioner (`step_ca_oidc_*`) with scopes `openid email ssh_principals`;
the user certificate takes its principals from the `ssh_principals` claim. User
certificates default to 8 h (24 h at most), host certificates to 8760 h. The keys come
from the inventory, so a rebuilt host is the same CA; only the database (issued
certificates, used tokens) starts empty. Open `step_ca_port` (8443) in
`inner_pf_public_tcp` or `inner_pf_tailnet_tcp`. The run ends by fetching `/health` at
the first DNS name, the way clients reach it.

## Tang

OpenBSD has no packages for Tang or its library jose, so `build_tang` builds them on the
builder, like `build_miniroot`:

    ansible-playbook acidnetworks.bastion_openbsd.build_tang

It downloads the releases pinned in `roles/settings/defaults/main.yml` (`jose_version`,
`tang_version` and their sha256), builds them against base LibreSSL (tang needs
`-D_BSD_SOURCE`, nothing else), and checks the result: the built `tangd` has to serve a
signed advertisement and answer a key exchange exactly as `jose` computes it. Then
`pkg_create` makes `jose-<v>.tgz` and `tang-<v>.tgz` in the deploy directory's `.build/`.
tang's package depends on jose, jansson and llhttp, creates `_tang` (uid `tang_uid`) and
carries `/etc/rc.d/tangd`, which runs `tangd -l -p 7654 /var/db/tang`.

With `tang_sig_jwk` in the inventory, `inner` installs both packages (`pkg_add -D
unsigned`), writes `tang_sig_jwk` and `tang_exc_jwk` to `/var/db/tang` (mode 0400,
`_tang`), and runs `tangd` on `tang_port`. Generate the keys once with `jose jwk gen -i
'{"alg":"ES512"}'` and `'{"alg":"ECMR"}'` and keep them in the inventory: a rebuilt host is
then the same Tang server, and Clevis bindings against it survive. Open the port in
`inner_pf_tailnet_tcp`; with `tang_check_address` (the tailnet address) the run fetches
the advertisement from the controller too.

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

    age -d -i "$BASTION_AGE_IDENTITY" "$BASTION_KEYDISK_DIR/<host>-keydisk.age" |
      ssh -p 2222 root@<address> 'dd of=/dev/rsd0d obs=64k'
    # on the outer system
    bioctl -c C -k sd0d -l sd0e softraid0     # fsck and mount its partitions, repair
    dd if=/dev/zero of=/dev/rsd0d bs=512 count=<size of d>
    reboot                                    # never bioctl -d

## Layout

    bin/unlock                  controller side of an unlock
    bin/age-tty                 age with its PIN prompt on the operator's terminal
    files/outer/unlock.sh       forced command on the outer system
    files/inner/keydisk-wipe.sh inner boot hook
    files/install/              build-inner.sh and the inner disklabel template
    playbooks/                  build_miniroot, provision, outer_finalize, build_inner,
                                enroll, patch, upgrade_inner, inner, build_tang
    roles/settings/             defaults every playbook loads
    roles/inner_pf/             inner pf ruleset, fixed DNS, rollback guard
    roles/tailscale/            Tailscale with an optional saved state
    roles/step_ca/              step-ca with an SSH CA and an OIDC provisioner
    roles/tang/                 Tang from build_tang's packages, keys from the inventory
    galaxy.yml, meta/           collection metadata
    inventory/lab.yml           the lab's inventory
    packer/, Vagrantfile        lab
    tests/                      see the table above
