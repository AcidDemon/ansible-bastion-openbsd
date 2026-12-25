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
| `tests/test-inner.yml` | builder, unlocked target | the recordings partition moves from `/var/log/sessions`, not while busy; inner pf lets SSH in and only the allowlist out, drops public pings, keeps trusted sources out of `<bruteforce>` while an untrusted one lands there and expires, a ruleset that locks SSH out is rolled back; sndiod off, idle shells time out; a saved Tailscale state is written once |
| `tests/test-sshd.yml` | unlocked target | the hardened settings are in effect, a certificate from a throwaway CA logs in only with the user's principal, stale principals files go, ProxyJump works, a configuration that locks the admin out is rolled back, a second run changes nothing |
| `tests/test-dns.yml` | unlocked target | from a resolv.conf tailscaled owns and no root key: resolv.conf on unbound, tailscaled with `--accept-dns=false`, the built-in root key, answers validate and a bad signature is SERVFAIL, only unbound reaches the DNS servers and MagicDNS only on the tailnet interface; a stand-in for MagicDNS on `unbound_magicdns` answers the tailnet's names and reverse names, and with it gone they are SERVFAIL and none shows up on the egress interface |
| `tests/test-step-ca.yml` | unlocked target | step-ca with a throwaway CA: runs, secrets `_step-ca`-only, `/health` over pf's public port, `/ssh/roots` serves the SSH key, a second run changes nothing |
| `tests/test-tang.yml` | builder, unlocked target | `build_tang` packages install, `tangd` runs as `_tang` on 0400 keys, the advertisement is signed by the given key, a key exchange matches `jose`, 7654 is closed outside the tailnet, a second run changes nothing |
| `tests/test-wipe-guard.yml`, `tests/test-rescue-disk-check.yml`, `tests/test-enroll-preflight.yml` | controller | provisioning guards, enrollment preflight |
| `sh tests/test-age-tty.sh` | controller | a passphrase identity fails with plain age under Ansible and decrypts through `bin/age-tty` |
| `sh tests/test-unlock-lookup.sh` | controller | `bin/unlock` finds the outer host without running a secrets vars plugin, says why when it cannot, takes it from `BASTION_OUTER_TARGET` under a playbook, and starts ssh only after age is done |
| `sh tests/test-patch-skip.sh` | controller | `patch` skips the layer that is not running with a reason instead of an unreachable error |
| `sh tests/test-recording-retention.sh` | controller | retention deletes old recordings only up to epitropos-forward's cursor, none without one |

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
On the inner system it then runs `pkg_add -u` and restarts the running daemons that come
from packages. `build_tang`'s packages are not on the mirror; that `pkg_add` finds no
updates for them is not an error.

`upgrade_inner` runs `sysupgrade -n` on the inner system, reboots into the
outer system and unlocks with `bin/unlock --upgrade`. That writes a `boot.conf` with two
lines: `boot sr0a:/bsd.upgrade`, which runs the upgrade, and `boot sr0a:/bsd`, which the
loader falls through to once the installer has removed `/bsd.upgrade`. Back up, it runs
`pkg_add -u` for the new release; build `build_tang`'s packages again for it. The outer
system is upgraded with a plain `sysupgrade` while it is up.

## Inner system

    ansible-playbook acidnetworks.bastion_openbsd.inner -e target_host=<host> -K

Run it while the host is unlocked. In order: the recordings partition moves to
`/var/log/ssh-sessions` if the system still has it on `/var/log/sessions`, as builds
before that change did; role `unbound` makes unbound(8) the resolver; role `inner_pf`
writes the pf ruleset; role `sshd` writes `sshd_config`; role `inner_hardening` switches
sndiod off and sets idle shell timeouts; role `tailscale` installs Tailscale and starts it.

The partition move edits fstab, unmounts, renames the mount point and mounts again. It
refuses while any file on the partition is open (`fstat -f /var/log/sessions` says which).

### DNS

unbound listens on 127.0.0.1 and ::1 for the host alone, validates DNSSEC and forwards
to `unbound_forwarders` (`inner_pf_dns_servers`) on port 53. resolvd(8) is off and
`/etc/resolv.conf` names only 127.0.0.1; role `tailscale` sets `--accept-dns=false`, so
tailscaled leaves it alone. Names under `unbound_tailnet_domains` (the tailnet's MagicDNS
suffix) and the tailnet's reverse zones (100.64.0.0/10, fd7a:115c:a1e0::/48) go only to
`unbound_magicdns` (`inner_pf_magicdns`, MagicDNS, which tailscaled routes into the
tailnet), unsigned answers accepted. While MagicDNS is unreachable (tailscaled down) they
are SERVFAIL, never sent to the forwarders; while it is reachable but does not answer
(tailscaled hung) lookups time out, and they work again as soon as it answers. Public
names may not answer with private, shared (100.64.0.0/10), link-local or ULA addresses
(DNS rebinding); the tailnet's domains may. There is no remote control.

Where `/var/unbound/db/root.key` is missing the role writes unbound-anchor's built-in root
key, which unbound keeps current through the forwarders (RFC 5011). DNS over TLS to the
forwarders would need `forward-tls-upstream: yes`, forwarders as `<address>@853#<name>`
and port 853 instead of 53 in inner_pf; it is not set up.

### pf

pf lets in the TCP ports in `inner_pf_public_tcp` (default 22), `inner_pf_web_tcp`
without the rate limit (HTTPS: a browser opens several connections per page),
`inner_pf_tailnet_tcp` from the tailnet only, and Tailscale's UDP port. A source that opens public ports faster
than `inner_pf_conn_rate` lands in `<bruteforce>`; an hourly cron job deletes entries
older than `inner_pf_bruteforce_expire` (one day). The tailnet and `inner_pf_trusted`
(admin addresses) pass before that check and never land there. Tailnet passes, pings
included, are bound to `inner_pf_tailnet_if` (`tun`, tailscaled's interface group); other
pings are dropped without an answer. Packets that fail the unicast reverse path check
(`urpf-failed`) are blocked.

Out it lets only DHCP, IPv6 neighbour discovery, DNS from unbound (`_unbound`) to
`inner_pf_dns_servers` and, on `inner_pf_tailnet_if`, to MagicDNS, NTP, HTTPS, Tailscale's
UDP port, TCP from the user to the port in each `inner_pf_tailnet_egress_tcp` item on the
tailnet, SSH to `inner_pf_ssh_destinations`, STUN to `inner_pf_stun_destinations` and ping
to `inner_pf_icmp_destinations`; blocked packets go to pflog.

A changed ruleset is loaded with the old one queued to come back after
`inner_pf_rollback_seconds` (90). It is kept only once a new connection to the SSH port
Ansible uses gets through; otherwise the run stops and the old ruleset returns by itself.

### sshd

Role `sshd` owns `/etc/ssh/sshd_config` (build-inner.sh only writes a first one): public
keys only, no root, ML-KEM/sntrup/curve25519 key exchange, chacha20-poly1305 and
AES-256-GCM, ETM SHA-2 MACs, ed25519 and RSA-SHA2 host keys, `MaxAuthTries 3`,
`MaxSessions 3`, `LoginGraceTime 60`, `ClientAliveInterval 300` with `ClientAliveCountMax
2`, `LogLevel VERBOSE` (it logs which key or certificate logged in). TCP and agent
forwarding stay on for ProxyJump, `GatewayPorts clientspecified`, no stream-local or X11
forwarding. OpenSSH's per-source penalties stay at their defaults, with
`sshd_penalty_exempt` (the tailnet and `inner_pf_trusted`) exempt.

`sshd_allow_users` (default: the user Ansible logs in as) and `sshd_allow_groups` decide
who may log in; a user has to match both when both are set. With
`sshd_trusted_user_ca_keys` (the SSH CA's public key) sshd accepts user certificates that
carry one of the user's principals from `sshd_principals`, e.g. `{admin: [admin,
deploy]}`; users missing on the host are skipped, and principals files for users not in
the mapping are removed.

A new `sshd_config` has to pass `sshd -t`, then sshd reloads with the old file queued to
come back after `sshd_rollback_seconds` (90). It is kept only once a fresh SSH login as
Ansible's user works.

### Hardening

sndiod is switched off; smtpd stays for daily(8) and security(8) mail. `/etc/profile`
sets `TMOUT` for login shells: 900 seconds for users, 300 for root, read-only there.

### Tailscale

`tailscale_state`, a saved `tailscaled.state` (from SOPS, say), is written to
`/var/db/tailscale` only where there is no state yet, so a rebuilt host comes back as the
same node with the same address. With `tailscale_expected_ipv4` set the run checks that
address and says what to do when the node needs a new login. The role sets
`--accept-dns=false`, which stays in the state; a resolv.conf tailscaled wrote before
that is put back.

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

## Session recording

OpenBSD has no packages for katagrapho, epitropos or theatron, so `build_recording` builds
the commits pinned in `roles/settings/defaults/main.yml` on the builder:

    ansible-playbook acidnetworks.bastion_openbsd.build_recording

The controller fetches the sources (theatron-v2 is private and comes over the controller's
SSH key) and checks they are the pinned commits. The builder runs `cargo build --release
--locked` and `npm ci && npm run build` as the unprivileged `_recbuild`, checks that every
katagrapho and epitropos binary reports its commit (theatron's report none), and as root
`pkg_create` makes `katagrapho-<v>.tgz`, `epitropos-<v>.tgz` and `theatron-<v>.tgz` in
`.build/`, `<v>` being `<name>_version` and the commit's UTC time, e.g. `0.1.0.20261120143005`,
with the short commit in the package's comment; `<name>-<ref>.pkgname` tells the roles which
package the pinned ref became. The packages create their accounts (`_katagrapho`,
`_katagrapho-readers`, `_session-proxy`, `_epitropos-forward`, `_epitropos-collector`,
`_theatron`, uids 990 to 995) and carry `/etc/rc.d/epitropos_collector`,
`epitropos_sentinel`, `epitropos_reaper` and `theatron`.
When a ref changes, `inner` replaces the installed package with the new build
(`pkg_add -u`, also to an older commit). A rebuild of the same commit has the same version
and is not installed over the old one; remove it with `pkg_delete` first. Without
epitropos no user in class `recorded` can log in, so keep the session that ran
`pkg_delete` open until `inner` has installed the new one.

To release a fix in katagrapho, epitropos or theatron: commit and push it in its repo,
set the `*_git_ref` in `roles/settings/defaults/main.yml` to that commit (and `*_version`
when the release number changes), run `build_recording`, then `inner`.

With `session_recording_theatron_recipient` in the inventory, `inner` installs katagrapho
and epitropos (role `session_recording`). Users in `session_recording_users` get login
class `recorded`, whose `shell=` is epitropos; it starts the shell from their passwd
entry and records the session through katagrapho, encrypted to theatron's recipient and
`session_recording_extra_recipients`, into `/var/log/ssh-sessions`. A recording failure
denies the session (`fail_policy` closed). `/etc/epitropos/config.toml` is root's, 0644,
with `use_reaper` from `session_recording_use_reaper` (off). The collector listens on
127.0.0.1:`session_recording_collector_port` (8444), the sentinel scans what it stores,
and cron runs `epitropos-forward push --once` every five minutes once the forwarder is
enrolled, which stays a manual step, as root:

    su -s /bin/sh _epitropos-collector -c 'epitropos-collector enroll <host>'
    su -s /bin/sh _epitropos-forward -c 'epitropos-forward enroll --collector 127.0.0.1:8444 \
      --token <token> --expect-fingerprint <fingerprint>'

A weekly job deletes recordings older than `session_recording_retention_days` (90), but
only those epitropos-forward has shipped; until it is enrolled nothing is deleted.
Manifests stay. The collector's store has no retention.

New login classes and recorder files are installed with the old ones queued to come
back after `session_recording_rollback_seconds` (90). They are kept only once a fresh SSH
login as Ansible's user works, which proves recording only when that user is recorded.

With `theatron_oidc_issuer` in the inventory, role `theatron` runs the viewer on
`theatron_bind` (127.0.0.1:8730) as `_theatron`, with OIDC sign-in. `theatron_oidc_env`
(`THEATRON_OIDC_CLIENT_SECRET=...`) and the settings share `/etc/theatron/theatron.env`,
0400. With `theatron_analyst` cron sweeps new recordings every five minutes through the
LLM at `theatron_analyst_llm_url`; open its port for `theatron_collector_user` in
`inner_pf_tailnet_egress_tcp`.

With `tls_front_acme_email` in the inventory, role `tls_front` puts relayd in front on
`tls_front_port` (443) with security headers and a CSP: `/api/` goes to theatron, the rest
to httpd on loopback, which serves the web build. lego gets the certificate from Let's
Encrypt over DNS-01 at Cloudflare (`tls_front_cloudflare_dns_api_token`) and renews it from
cron. Open the port in `inner_pf_web_tcp`.

The lab has no IdP and no public name, so only `session_recording` can be rehearsed
there. `inventory/lab.yml` records `labadmin`; with the packages built and a throwaway
key from `age-keygen -o .vagrant/lab-recording.key`:

    ansible-playbook playbooks/inner.yml -e target_host=lab -K \
      -e session_recording_theatron_recipient=$(age-keygen -y .vagrant/lab-recording.key)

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
                                enroll, patch, upgrade_inner, inner, build_tang,
                                build_recording
    roles/settings/             defaults every playbook loads
    roles/unbound/              unbound as the validating resolver, MagicDNS for the tailnet
    roles/inner_pf/             inner pf ruleset, rollback guard
    roles/sshd/                 sshd_config, SSH CA trust, rollback guard
    roles/inner_hardening/      sndiod off, idle shell timeouts
    roles/tailscale/            Tailscale with an optional saved state
    roles/step_ca/              step-ca with an SSH CA and an OIDC provisioner
    roles/tang/                 Tang from build_tang's packages, keys from the inventory
    roles/session_recording/    katagrapho, epitropos, collector, sentinel, rollback guard
    roles/theatron/             theatron and its analyst
    roles/tls_front/            relayd and httpd in front of theatron, lego certificates
    galaxy.yml, meta/           collection metadata
    inventory/lab.yml           the lab's inventory
    packer/, Vagrantfile        lab
    tests/                      see the table above
