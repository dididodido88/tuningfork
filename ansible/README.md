# tuningfork: Ansible

Ansible configuration for Rocky Linux 9, Windows Server and Windows 11 Desktop, across the
**CRGS00**, **CRGS01**, **CRGS02** and **lab** environments. Built for air-gapped networks: every role
and collection it needs is vendored in this repository.

## Layers

After four preparation steps, each host gets three layers, and the SIEM VM a fourth. `playbooks/site.yml` applies them in this order:

| Layer | What | Applies to | Playbook | Role(s) |
|---|---|---|---|---|
| Prep: Certificates | Root CA in the trust store; host certificate, key, p12, full chain | `rocky9` | `certificates.yml` | `certificates` |
| Prep: Repositories | DNF repos on the internal mirror + GPG keys | `rocky9` | `repositories.yml` | `repositories` |
| Prep: Data disks | Partition, format and mount blank disks by UUID | `linux` | `filesystems.yml` | `filesystems` |
| Prep: Retire cloud-init | Remove `cloud-user` and its sudo rule; uninstall or disable cloud-init (only needed for first boot) | `rocky9` | `cloud_init_cleanup.yml` | `cloud_init_cleanup` |
| 1. Hardening | CIS RHEL 9 benchmark (ansible-lockdown) | `rocky9` | `cis_rhel9.yml` | `RHEL9-CIS` (vendored) |
| 2. Common OS | Settings every host of an OS family gets | `linux`, `windows`, `windows_server`, `windows_desktop` | `linux_common.yml`, `windows_common.yml` | `linux_common`, `windows_common`, `windows_server_common`, `windows_desktop_common` |
| 2. CLI tools | btop, htop, jq, yq, tree, ripgrep, fd, bat, SELinux utilities (semanage, audit2allow) | `rocky9` | `cli_tools.yml` | `cli_tools` |
| 2. AD logins | Join Active Directory; AD + local logins, home directories, SSH and sudo by AD group (when `sssd_ad_enabled`) | `rocky9` | `sssd_ad.yml` | `sssd_ad` |
| 3. Server role | What the host is for | `nas_servers`, `db_servers`, `registry_servers` | `nas_server.yml`, `database_server.yml`, `harbor.yml` (which ends with `harbor_content.yml`) | `nas_server`, `database_server`, `harbor`, `harbor_content` |
| 3. Kubernetes clients | kubectl on `kubectl_hosts`; bastion tools (helm, k9s, kubectx/kubens), shared cluster contexts | `kubectl_hosts`, `k8s_bastions` | `kubectl.yml`, `k8s_bastion.yml` | `kubectl`, `k8s_bastion` |
| 3. Rancher cluster | Load balancer (keepalived virtual IP, HAProxy round robin with health checks); RKE2 from the mirror, images from Harbor. Rancher Server itself: Terraform (`terraform/k8s`), by hand | `lb_rancher`, `rke2_rancher` | `load_balancer.yml`, `rke2_rancher.yml` | `load_balancer`, `rke2_server` |
| 3. Application cluster | RKE2 for the application workloads, with a `/scratch` disk: standalone (Ansible installs RKE2) or managed by Rancher (`app_cluster_rancher_managed`), behind `lb-app` | `lb_app`, `rke2_app` | `load_balancer.yml`, `rke2_app.yml` | `load_balancer`, `rke2_server` |
| 4. SIEM VM | Loopback-only mail relay; Wazuh indexer, manager and dashboard from checked artifacts | `siem_servers` | `siem.yml` (`postfix_relay.yml`, `wazuh_server.yml`) | `postfix_relay`, `wazuh_server`, `siem_artifacts` |

Membership in an inventory group decides what runs; roles don't check the OS themselves.

Every role has a `README.md` that explains what it does and lists every variable with its default:
see [Role documentation](#role-documentation).

### Common Linux configuration (`linux_common`)

| Area | Result | Main variables |
|---|---|---|
| NTP | chrony with the environment's NTP servers | `linux_common_ntp_servers` |
| Banner | `/etc/motd`, `/etc/issue`, `/etc/issue.net` | `linux_common_banner_text` |
| IPv6 | Enabled or disabled through `/etc/sysctl.d/70-tuningfork-ipv6.conf` | `linux_common_ipv6_enabled` |
| journald | Persistent logs across reboots; retention period and size limits | `linux_common_journald_storage`, `linux_common_journald_max_retention` |
| Bash prompt | Coloured prompt (time, user, host, path, git branch; red for root) and lighter-blue directories in `ls`. Not on Proxmox VE hosts | `linux_common_prompt_enabled`, `linux_common_prompt_colours` |

Each area has an on/off switch (`linux_common_<area>_enabled`; for IPv6, `linux_common_ipv6_manage`).

### How CIS and `linux_common` share settings

The CIS role also configures chrony, banners, IPv6 and journald. To stop the two roles
overwriting each other, `playbooks/group_vars/rocky9.yml`:

- turns off CIS rules 2.3.2 (chrony config), 1.7.1–1.7.3 (banner text), 3.1.1 (IPv6 disable)
  and 6.2.1.3 (journald rotation) **while the matching `linux_common` area is enabled**, and
- sets the CIS variables that are still used (the time server list, banner text, whether IPv6 is
  required) from the `linux_common_*` values.

So each setting has one source: `inventories/<ENV>/group_vars/linux.yml`. If you disable a
`linux_common` area, CIS manages it again.

### CIS lockout safeguards

Several CIS rules can cut off SSH, sudo or console login. The CIS play
(`playbooks/cis_rhel9.yml`) protects access in three ways:

1. **Pre-checks** (`roles/cis_safeguards/tasks/preflight.yml`) run before CIS. They fix what's
   needed and **stop the host** if a risk remains.
2. **Post-checks** (`verify.yml`) run after CIS and its handlers (sshd restart, crypto policy).
   They drop the SSH connection, open a new one and run sudo.
3. **Staged rollout**: 1 host, then 25%, then the rest (`serial`). With
   `max_fail_percentage: 0`, any failure stops the remaining hosts.

| Risk | CIS rule | Protection |
|---|---|---|
| SSH limited to the Ansible account only (role default `AllowUsers <ansible user>`) | 5.1.7 | `AllowUsers` cleared. Access is controlled by `AllowGroups` = `cis_safeguards_ssh_allow_groups`. The Ansible account is added to `sshusers`. The pre-check **stops** if a local interactive user is in none of the allowed groups. |
| Leftover `AllowUsers` line (sshd then requires both lists) | 5.1.7 | Removed from `sshd_config`. The post-check confirms it's gone. |
| Root SSH disabled while Ansible connects as root | 5.1.20 | The pre-check stops if `ansible_user` is root. |
| `NOPASSWD` sudo changed to `PASSWD`, so `become` fails | 5.2.4 | The Ansible account gets `/etc/sudoers.d/90-<account>`, which is excluded from the change. |
| Automation account password expires, then is locked by the inactive lock | 5.4.1.x | The pre-check stops if the Ansible account's password can expire. New ageing limits aren't forced on existing accounts. |
| Firewall started without SSH allowed | 4.1.2 | The SSH port is added to the default zone before CIS starts firewalld. |
| Strict reverse-path filter drops traffic on multi-homed hosts | 3.3.7 | The pre-check stops on hosts with more than one IPv4 interface unless `cis_safeguards_strict_rp_filter_confirmed: true`. Local container and VM bridges (Docker `docker0`/`br-*`, Podman, libvirt, CNIs) don't count (`cis_safeguards_rp_filter_ignore_interfaces`). |
| IPv6 disabled on a host managed over IPv6 | linux_common / 3.x | `linux_common` and the pre-check stop if the host is reached over IPv6 or has no IPv4 default route. |
| SELinux goes from disabled to enforcing without relabelling, and logins fail after reboot | 1.3.1.x | That run sets permissive and schedules `/.autorelabel` instead. Reboot, then run CIS again to set enforcing. |
| PAM profile replaced, dropping features or overwriting unmanaged PAM | 5.3.2.x | Only runs when `rhel9cis_disruption_high: true` (off in every environment). If you turn it on, the pre-check stops hosts whose profile isn't plain `sssd`/`local`. |
| Root locked out at the console after failed logins | 5.3.3.1.3 | Root unlocks automatically after `rhel9cis_root_unlock_time` (60 s). |
| Host halts when the audit log disk fills | 6.3.2.3 / 6.3.2.4 | Audit logging is suspended and the event logged instead (`inventories/<ENV>/group_vars/rocky9.yml`). **This doesn't meet those two CIS controls.** Set `halt`/`single` if strict compliance matters more than uptime. |
| GRUB password blocks console recovery | 1.4.1 | Stays off. |
| Risky changes (`rhel9cis_disruption_high`) | many | Off in every environment. |

Settings CIS still applies that change how people log in (not lockouts, but plan for them):

- `DisableForwarding yes` (5.1.10): no port or agent forwarding, so a host can't be used as an SSH
  jump host. Set `rhel9cis_rule_5_1_10: false` in host_vars for jump hosts.
- `GSSAPIAuthentication no` (5.1.11): no Kerberos single sign-on over SSH. Keys and passwords still work.
- `MaxAuthTries 4` (5.1.16): clients that try many keys fail. Use `IdentitiesOnly yes` client-side.
- Crypto policy `NO-SHA1`, no CBC, no chacha20, no EtM for SSH (1.6.x): very old SSH clients can't connect.
- `su` restricted to the empty `sugroup` (5.2.7): use `sudo` instead.
- Idle shell timeout of 6 hours (`TMOUT`, 5.4.3.2; `rhel9cis_shell_session_timeout` in
  `playbooks/group_vars/rocky9.yml`). The benchmark asks for at most 15 minutes, so a CIS scan
  reports this control as failed: an accepted deviation.
- Removing X11 server packages (2.1.x) ends graphical login on any host that has one.
- When IPv6 stays enabled, router advertisements are ignored (3.3.11). Hosts that get their IPv6
  address from SLAAC lose it.

**Keep console access** (hypervisor or out-of-band) to every host before the first CIS run: it's
the recovery path if something still goes wrong. CIS backs up the PAM profile before it changes it
(`authselect backup-list`).

## Certificates (`certificates`)

`playbooks/certificates.yml` runs first in `site.yml`. It adds the environment's root CA to the system
trust store and installs each host's pre-generated certificate and key. The files are **not** in this
repository. They are read on the control node from:

```
/srv/security/certificates/files/<certificates_env_dir>/ca/ca.cert.pem
/srv/security/certificates/files/<certificates_env_dir>/<short hostname>/<short hostname>.{crt,key,p12,fullchain.crt}
```

`certificates_env_dir` is set in `inventories/<ENV>/group_vars/all/main.yml` (`lab.local`, `crgs00.local`, ...).
The short hostname comes from the inventory name (`registry` for `registry.lab.local`).

| Source | Destination on the host | Owner / mode |
|---|---|---|
| `ca/ca.cert.pem` | `/etc/pki/ca-trust/source/anchors/<env dir>-root-ca.pem`, then `update-ca-trust extract` | root:root 0644 |
| `<host>.crt` | `/etc/pki/tls/certs/host.crt` | root:root 0644 |
| `<host>.fullchain.crt` | `/etc/pki/tls/certs/host.fullchain.crt` | root:root 0644 |
| `<host>.key` | `/etc/pki/tls/private/host.key` | `certificates_key_owner`:`certificates_key_group` 0600 |
| `<host>.p12` | `/etc/pki/tls/private/host.p12` | `certificates_key_owner`:`certificates_key_group` 0600 |

Before copying anything to a host, the play checks on the control node (with `openssl`) that all five files exist and
are readable, the certificate chains to the CA, the key matches the certificate, the certificate hasn't
expired, and it covers the host's FQDN. If any check fails, that host gets nothing. Turn the `openssl` checks off with
`certificates_verify: false`. Key contents never appear in logs or `--diff` output.

**Control node access.** Run the play on the control node that holds `/srv/security/certificates/files`
(an execution environment needs that path mounted). The control node reads the files as the user running
`ansible-playbook`. `become` only applies on the target host. Give that user read access through a group
instead of using `sudo ansible-playbook`:

```sh
chgrp -R certdeploy /srv/security/certificates/files
chmod -R g+rX,o-rwx /srv/security/certificates/files
usermod -aG certdeploy ansible
```

## Common CLI tools (`cli_tools`)

`playbooks/cli_tools.yml` installs the same tools and SELinux utilities on every Rocky 9 host from the internal mirror:

| Tool | Package | Repo | Command |
|---|---|---|---|
| btop | `btop` | EPEL | `btop` |
| htop | `htop` | EPEL | `htop` |
| jq | `jq` | AppStream | `jq` |
| yq | `yq` (Go, v4) | EPEL | `yq` |
| tree | `tree` | BaseOS | `tree` |
| ripgrep | `ripgrep` | EPEL | `rg` |
| fd | `fd-find` | EPEL | `fd` |
| bat | `bat` | EPEL | `bat` |
| SELinux core tools | `policycoreutils` | BaseOS | `restorecon`, `semodule`, `setfiles`, `fixfiles` |
| SELinux management | `policycoreutils-python-utils` | AppStream | `semanage`, `audit2allow`, `audit2why` |

Add packages for an environment or group with `cli_tools_extra_packages` (e.g. in
`inventories/<ENV>/group_vars/rocky9.yml`). Set `cli_tools_state: latest` to upgrade them on every run.
If the mirror lacks a package (e.g. EPEL isn't synced), the play fails and names it.

## Active Directory logins (`sssd_ad`)

`playbooks/sssd_ad.yml` runs after the common Linux configuration. It joins the host to AD with
`adcli` (a computer object in `sssd_ad_computer_ou`) and configures sssd (`id_provider = ad`).
- **Who can log in:** local accounts as before, plus AD users in `sssd_ad_ssh_groups` or `sssd_ad_admin_groups`.
- **Home directories:** created on first login (authselect `with-mkhomedir` + oddjobd).
- **IDs:** POSIX IDs come from `uidNumber`/`gidNumber` in AD.
- **SSH:** the AD groups are added to sshd `AllowGroups` through `cis_safeguards_ssh_allow_groups` (rerun
  `cis_rhel9.yml` after turning AD on or changing groups). `/etc/ssh/sshd_config.d/40-sssd-ad.conf` allows password
  logins (`sssd_ad_ssh_password_auth`), overriding the `PasswordAuthentication no` cloud-init wrote.
- **Checks:** clock offset before joining; PAM/NSS use sssd; sshd accepts password logins; optional
  `sssd_ad_test_user` resolves and passes the PAM account check.
- **sudo:** `sssd_ad_admin_groups` get `/etc/sudoers.d/50-ad-admins` (password required).

Turn it on per environment with `sssd_ad_enabled: true` and the `sssd_ad_*` settings in
`inventories/<ENV>/group_vars/linux.yml`. The join password goes in `vault_sssd_ad_join_password` in
`group_vars/all/vault.yml`. Only lab is enabled today. **AD-side setup** (join account, OU, groups,
UID/GID ranges and PowerShell to assign them, SSH and sudo by group, troubleshooting) and the
domain-join vs LDAP-only comparison are in [docs/active-directory.md](docs/active-directory.md).

## Harbor registry (`harbor`)

`playbooks/harbor.yml` runs on `registry_servers` and installs **Harbor**, the container image and Helm chart (OCI)
registry, at `https://registry.<domain>` (lab: the host `registry.lab.local` itself).
- It uses Docker CE (from the `docker-ce-stable` mirror repo) and Harbor's offline installer from
  `<env_repo_base_url>/harbor/<version>/`. The certificate is the host certificate from `certificates`, which must
  include the `registry` name.
- It then initialises Harbor through its API: AD logins (LDAPS; the local `admin` and robot accounts stay usable),
  projects (`library` public, `charts`), AD group roles, robot accounts (`k8s-pull`, `ci-push`) and garbage collection.
- At the end it loads the images and Helm charts from the mirror (`playbooks/harbor_content.yml`, role
  `harbor_content`): the Rancher or RKE2 images into `rancher`, the application images into `mirror`, and the
  charts into `charts`. Each archive is pinned by sha256; a loaded set isn't downloaded again.
  See [roles/harbor_content/README.md](roles/harbor_content/README.md).
- Clients use `registry.lab.local/<project>/<image>:<tag>` and `oci://registry.lab.local/charts/<chart>`.
- CIS 3.3.1 (IP forwarding off) is turned off for `registry_servers` (`playbooks/group_vars/registry_servers.yml`),
  because Docker needs forwarding for its published ports.

Settings: `inventories/<ENV>/group_vars/registry_servers.yml`, secrets `vault_harbor_*`. **Files to download for the
mirror**, prerequisites (DNS alias, certificate SAN, AD bind account and groups), client usage, backups, upgrades and
Trivy: [docs/harbor.md](docs/harbor.md).

## Kubernetes clients (`kubectl`, `k8s_bastion`)

- `playbooks/kubectl.yml` installs a pinned `kubectl` and `kubectl-convert` (`kubectl_version` in `group_vars/all/main.yml`) from
  `<env_repo_base_url>/kubernetes/kubectl/<version>/` on every host in `kubectl_hosts`. Each version gets its own directory,
  and a symlink in `/usr/local/bin` points at the active one.
- `playbooks/k8s_bastion.yml` builds the Kubernetes bastion (`k8s_bastions`, lab: `mgmt.lab.local`):
  - kubectl, plus helm (from `<mirror>/helm/<version>/`), k9s and kubectx/kubens (from `<mirror>/kubernetes/<tool>/<version>/`)
  - shared cluster contexts without credentials (`k8s_bastion_clusters`)
  - a `KUBECONFIG` set up at login
  - AD logins for the bastion group (`sssd_ad_extra_ssh_groups`, lab: `sg-lab-k8s-users`)

Files to download, versions and checksums, and using the bastion: [docs/kubernetes-clients.md](docs/kubernetes-clients.md).

## Rancher cluster (`load_balancer`, `rke2_server`)

Rancher Server runs on its own RKE2 cluster of 1 or 3 nodes (`rke2_rancher`) behind one load
balancer (`lb_rancher`), at `https://rancher.<domain>`.

- `playbooks/load_balancer.yml`:
  - keepalived holds the virtual IP;
  - HAProxy spreads 80/443 (Rancher UI), 6443 (Kubernetes API) and 9345 (RKE2 registration)
    round robin over exactly the nodes of `rke2_rancher`, each with a health check;
  - `sudo haproxy-status` on the load balancer shows health and the share of traffic per node.
- `playbooks/rke2_rancher.yml`, one node at a time:
  - installs RKE2 from the artifacts on the mirror, with every image pulled from Harbor's
    `rancher` project;
  - keeps its data on the `/var/lib/rancher` and `/var/lib/kubelet` disks;
  - writes the admin kubeconfig to `~/.kube/<ENV>-rancher-cluster.yaml` on the control node.
- Rancher Server is then deployed by hand with Terraform's Helm provider:
  `terraform/k8s/<ENV>/rancher-server`.
- **firewalld is off on RKE2 nodes** (RKE2's documented setup). The CIS firewall rules are off for
  `rke2_servers` (`playbooks/group_vars/rke2_servers.yml`), and network segmentation is the
  compensating control.

Downloads, images, prerequisites, run order, checks and upgrades: [docs/rancher.md](docs/rancher.md).

## Application cluster (`load_balancer`, `rke2_server`)

The application workloads run on a second RKE2 cluster of 1 or 3 nodes (`rke2_app`) behind
`lb-app`, at `app.<domain>`. Each node has a `/scratch` disk, labelled for containers. One
setting in `group_vars/all/main.yml`, `app_cluster_rancher_managed`, chooses the mode:

- `false`, standalone: `playbooks/rke2_app.yml` installs RKE2 as for the Rancher cluster, and
  `lb-app` carries 80, 443, 6443 and 9345. The kubeconfig lands at `~/.kube/<ENV>-app-cluster.yaml`.
- `true`, managed by Rancher: the play prepares the hosts only, and `lb-app` carries 80, 443 and
  6443 (Authorized Cluster Endpoint). The join through Rancher is the next phase.

Modes, load-balancing choices, the scratch disk and the run order:
[docs/app-cluster.md](docs/app-cluster.md).

## SIEM and observability stack

Wazuh, Prometheus, Grafana and their collectors on a dedicated SIEM VM per environment, with agents and
exporters on every monitored system. Every artifact is downloaded on the internet-connected download machine
from the list printed by `playbooks/siem_download_list.yml`, uploaded to the mirror (`env_repo_base_url`), and checked
against `inventories/<ENV>/group_vars/all/siem_versions.yml` before installation
(`playbooks/siem_artifacts.yml`). Guide: [docs/siem.md](docs/siem.md).

## Package repositories (`repositories`)

`playbooks/repositories.yml` runs right after `certificates.yml` in `site.yml` and points every Rocky 9 host at the
internal mirror before any play installs packages. It configures six repositories: `baseos`, `appstream`, `crb`,
`extras`, `epel` and `docker-ce-stable`.

The mirror's address is **`env_repo_base_url`** in `inventories/<ENV>/group_vars/all/main.yml`, the single base URL
for the RPM repositories, the Harbor installer and the Kubernetes client binaries. It's HTTPS, so the internal CA must
be trusted first: `site.yml` runs `certificates.yml` first, and `repositories.yml`, `harbor.yml`, `kubectl.yml` and
`k8s_bastion.yml` stop with a clear message if it hasn't run. `repositories_base_url` follows `env_repo_base_url`.

```yaml
# inventories/<ENV>/group_vars/all/main.yml
env_repo_base_url: https://maestro
```

GPG keys are set per environment in `inventories/<ENV>/group_vars/rocky9.yml`:

```yaml
repositories_gpg_keys:
  - name: RPM-GPG-KEY-Rocky-9
    url: "{{ repositories_base_url }}/rocky/repo/gpg/RPM-GPG-KEY-Rocky-9"
    fingerprint: 21CB256AE16FC54C6E652949702D426D350D275D   # optional; import fails on mismatch
  - {name: RPM-GPG-KEY-EPEL-9, url: "..."}
  - {name: docker-ce-stable.gpg, url: "..."}
```

Each repository's URL is `repositories_base_url` + its path in `repositories_paths`. The default layout is
`rocky/repo/$releasever/<repo>`, so on Rocky 9 the URLs are `<env_repo_base_url>/rocky/repo/9/baseos`,
`<env_repo_base_url>/rocky/repo/9/epel`, and so on. Override
`repositories_paths` if the mirror is laid out differently. Use `repositories_url_overrides` for one
repository on another server. To leave a repository disabled on a group of hosts, remove it from
`repositories_enabled` (e.g. `docker-ce-stable` on hosts that don't run Docker). All options are in
`roles/repositories/defaults/main.yml`.

What the play does:

1. Downloads each key to `/etc/pki/rpm-gpg/` and imports it into the RPM database, checking the
   fingerprint if one is given.
2. Writes each repository with `gpgcheck=1` and a `file://` key path. BaseOS, AppStream and CRB go in
   the stock `rocky.repo` and extras in `rocky-extras.repo`, so each repo ID is defined once and the
   internet `mirrorlist` is removed. RPM keeps these edited files when `rocky-repos` is upgraded.
3. Disables every other enabled repository (`repositories_disable_unmanaged`), so dnf never tries to
   reach the internet.
4. Runs `dnf makecache --refresh`, which fails straight away if a URL, the TLS trust or a key is wrong.

The CIS role's GPG checks pass: rule 1.2.1.1 needs the Rocky release key imported, and rule 1.2.1.2 needs
`gpgcheck=1`.

## Data disks (`filesystems`)

Terraform gives each VM empty data disks (`/var/log`, `/var/log/audit` and the paths of its role).
`playbooks/filesystems.yml` (before CIS in `site.yml`) turns each one into a mounted filesystem.
Full guide: [roles/filesystems/README.md](roles/filesystems/README.md).

**Who does what**

| Step | Done by | Detail |
|---|---|---|
| Create the disk, empty | Terraform | Position *n* in `data_disks` becomes Proxmox slot `scsi<n+1>`. |
| Say which disk is which | Terraform | Writes mount point, device path (`/dev/disk/by-id/...drive-scsiN`), size and filesystem type into `inventories/<ENV>/terraform_<unit>.yml`. |
| Partition, format, copy existing data, mount | Ansible | Only on a disk that is blank or that it set up itself for that mount point. Mounted by filesystem UUID. |

**How data is protected.** The play checks every volume before changing anything, and stops instead of
guessing when something doesn't match:

- A disk holding anything the role didn't create (a partition table, a filesystem, any signature) is never touched.
- Each disk is recognised by the partition name the role gave it. If disks were reordered, the play sees
  another volume's disk in the slot and stops, whether or not it is mounted.
- A disk smaller than the size Terraform created (`min_size_gb`) is refused.
- An existing filesystem is never reformatted.
- Existing data is copied only onto an **empty** filesystem. If an unmounted data disk already holds data
  and the directory has content too, the play stops and you choose which copy to keep.

**Managing disks.** Add, grow or move disks in Terraform (see
[terraform/README.md](../terraform/README.md), "Data disks"), apply, then run the playbook. Never
reorder `data_disks` or remove a disk from the middle of the list.

Hosts not built by Terraform define volumes by hand in any variable named `filesystems_volumes__<something>`
(all such variables are combined):

```yaml
# inventories/<ENV>/host_vars/<host>.yml
filesystems_volumes__host:
  - mount: /var/lib/pgsql
    disk: /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi3   # `ls -l /dev/disk/by-id/` on the host
    fstype: xfs
    min_size_gb: 100      # guard against the wrong disk
```

Don't define a Terraform-built VM's disks by hand as well: a mount point listed twice stops the play.

**How it works with CIS.** CIS 1.1.2.x requires `nodev`/`nosuid`/`noexec` on `/tmp`, `/home`, `/var`,
`/var/tmp`, `/var/log` and `/var/log/audit`. When one is missing, the CIS handler rewrites that fstab line
using the device path (`/dev/sdb1`), which **drops `UUID=`**. So `filesystems`:

- runs before CIS;
- adds the CIS options itself (table in `roles/filesystems/vars/main.yml`). Each option is added only while
  its `rhel9cis_rule_1_1_2_*` rule is enabled, so a rule you disable also drops the option;
- refuses `mount_opts` such as `exec` that would cancel an enabled CIS option.

CIS then finds nothing to change. The CIS post-check (`cis_safeguards`) also fails if any data-disk entry
lost `UUID=`. A disk-based `/tmp` requires `rhel9cis_tmp_svc: false` (the default).

Growing a filesystem, freeing the space of migrated data, and what each stop message means are in the
role's README ("Common tasks", "When the play stops").

## Layout

```
ansible.cfg                  roles_path, vendored collections_path, no default inventory
requirements.yml             record of vendored versions (used only to refresh them)
docs/                        longer guides (active-directory.md, app-cluster.md, harbor.md, kubernetes-clients.md, rancher.md, siem.md)
scripts/                     repository checks (check-no-requirement-ids.sh)
collections/                 VENDORED collections
roles/
  RHEL9-CIS/                 VENDORED ansible-lockdown role (see VENDORED.md)
  cis_safeguards/            pre-checks and post-checks around CIS (lockout protection)
  certificates/              root CA trust + pre-generated host certificates (files on the control node)
  repositories/              DNF repositories on the internal mirror, GPG keys
  filesystems/               data disks: GPT partition, mkfs, data migration, mount by UUID
  cloud_init_cleanup/        after first boot: remove cloud-user and its sudo rule, uninstall or disable cloud-init
  linux_common/              all Linux
  cli_tools/                 common CLI tools (btop, htop, jq, yq, tree, ripgrep, fd, bat) + SELinux utilities
  sssd_ad/                   Active Directory join + sssd (AD and local logins, SSH/sudo groups)
  windows_common/            all Windows
  windows_server_common/     Windows Server only
  windows_desktop_common/    Windows 11 Desktop only
  nas_server/  database_server/
  harbor/                    Harbor registry: Docker CE, offline installer, API initialisation (docs/harbor.md)
  kubectl/                   pinned kubectl from the mirror (any host in kubectl_hosts)
  k8s_bastion/               Kubernetes bastion: helm, k9s, kubectx/kubens, shared cluster contexts
  load_balancer/             keepalived virtual IP and HAProxy in front of an RKE2 cluster; haproxy-status (docs/rancher.md)
  rke2_server/               RKE2 server nodes from the mirror, images from Harbor (docs/rancher.md, docs/app-cluster.md)
  siem_artifacts/            download SIEM artifacts from the mirror and check their SHA-256 (docs/siem.md)
  postfix_relay/             SIEM VM: loopback-only Postfix relay, best-effort email (docs/siem.md)
  wazuh_server/              SIEM VM: Wazuh indexer, manager and dashboard, offline all-in-one (docs/siem.md)
  syslog_receiver/           SIEM VM: rsyslog receiving syslog from the Proxmox hosts and iDRACs
  snmp_trap_receiver/        SIEM VM: snmptrapd receiving SNMPv3 traps from the iDRACs (Dell MIB)
  node_exporter/             Prometheus node_exporter (operating system metrics)
  prometheus/  alertmanager/ SIEM VM: metrics, alert rules and alert email
  snmp_exporter/ pve_exporter/ SIEM VM: iDRAC (SNMPv3) and Proxmox API exporters
  grafana/                   SIEM VM: Grafana OSS (HTTPS, Prometheus data source, no internet calls)
  wazuh_agent_linux/         Wazuh agent on the Rocky VMs and Proxmox hosts (same version as the manager)
  proxmox_monitoring/        read-only Proxmox user and API token for pve-exporter
playbooks/
  site.yml                   runs everything in layer order (site_prepare.yml, cis_rhel9.yml, site_configure.yml)
  site_fast.yml              the same without CIS, for routine runs on hosts already hardened
  group_vars/                settings that apply to every environment (see below)
  *.yml                      one playbook per layer / server role
inventories/
  CRGS00/ CRGS01/ CRGS02/ lab/  hosts.yml, terraform_<unit>.yml (generated by ../terraform), group_vars/, host_vars/
```

## Role documentation

Each role's `README.md` has the same sections: what the role is for, where it runs (playbook,
hosts, tags, what it needs first), what it does step by step, every variable with its default,
and an example.

| Role | Purpose | Runs on |
|---|---|---|
| [certificates](roles/certificates/README.md) | Root CA trust and pre-generated host certificates | `rocky9` |
| [repositories](roles/repositories/README.md) | DNF repositories on the internal mirror, GPG keys | `rocky9` |
| [filesystems](roles/filesystems/README.md) | Data disks: partition, format, migrate, mount by UUID | `linux` |
| [cloud_init_cleanup](roles/cloud_init_cleanup/README.md) | Retire cloud-init after first boot | `rocky9` |
| [cis_safeguards](roles/cis_safeguards/README.md) | Lockout pre-checks and post-checks around CIS | `rocky9` |
| [RHEL9-CIS](roles/RHEL9-CIS/README.md) | CIS RHEL 9 benchmark (vendored, see `VENDORED.md`) | `rocky9` |
| [linux_common](roles/linux_common/README.md) | NTP, login banners, IPv6, journald | `linux` |
| [cli_tools](roles/cli_tools/README.md) | Common CLI tools and SELinux utilities | `rocky9` |
| [sssd_ad](roles/sssd_ad/README.md) | Active Directory join and logins | `rocky9` |
| [windows_common](roles/windows_common/README.md) | Time and logon banner | `windows` |
| [windows_server_common](roles/windows_server_common/README.md) | Windows Server only (no tasks yet) | `windows_server` |
| [windows_desktop_common](roles/windows_desktop_common/README.md) | Windows 11 Desktop only (no tasks yet) | `windows_desktop` |
| [nas_server](roles/nas_server/README.md) | NFS exports | `nas_servers` |
| [database_server](roles/database_server/README.md) | PostgreSQL | `db_servers` |
| [harbor](roles/harbor/README.md) | Harbor registry for images and Helm charts | `registry_servers` |
| [kubectl](roles/kubectl/README.md) | Pinned kubectl from the mirror | `kubectl_hosts` |
| [k8s_bastion](roles/k8s_bastion/README.md) | Kubernetes bastion tools, shared cluster contexts | `k8s_bastions` |
| [load_balancer](roles/load_balancer/README.md) | keepalived virtual IP, HAProxy round robin with health checks, `haproxy-status` | `load_balancers` |
| [rke2_server](roles/rke2_server/README.md) | RKE2 server nodes from the mirror, images from Harbor | `rke2_rancher`, `rke2_app` |
| [siem_artifacts](roles/siem_artifacts/README.md) | Download and check SIEM artifacts | `siem_servers` |
| [postfix_relay](roles/postfix_relay/README.md) | Loopback-only mail relay on the SIEM VM | `siem_servers` |
| [wazuh_server](roles/wazuh_server/README.md) | Wazuh indexer, manager and dashboard | `siem_servers` |
| [syslog_receiver](roles/syslog_receiver/README.md) | rsyslog receiver for the Proxmox hosts and iDRACs | `siem_servers` |
| [snmp_trap_receiver](roles/snmp_trap_receiver/README.md) | snmptrapd for SNMPv3 traps from the iDRACs | `siem_servers` |
| [alertmanager](roles/alertmanager/README.md) | Emails Prometheus alerts through the local relay | `siem_servers` |
| [snmp_exporter](roles/snmp_exporter/README.md) | Polls the iDRACs over SNMPv3 for Prometheus | `siem_servers` |
| [pve_exporter](roles/pve_exporter/README.md) | Reads the Proxmox API for Prometheus | `siem_servers` |
| [prometheus](roles/prometheus/README.md) | Metrics, scrape jobs from the inventory, alert rules | `siem_servers` |
| [grafana](roles/grafana/README.md) | Dashboards over HTTPS, Prometheus data source | `siem_servers` |
| [proxmox_monitoring](roles/proxmox_monitoring/README.md) | Read-only Proxmox user and API token for the SIEM VM | `proxmox_hosts` (first host) |
| [wazuh_agent_linux](roles/wazuh_agent_linux/README.md) | Wazuh agent, enrolled with the manager | `wazuh_agents` except `siem_servers` |
| [node_exporter](roles/node_exporter/README.md) | Operating-system metrics for Prometheus | `node_exporter_hosts` except `k8s_nodes` |

## Variables

Where to put a value, from lowest to highest precedence:

| Location | Use for |
|---|---|
| `roles/<role>/defaults/main.yml` | Org-wide defaults. Every option the role has is listed here and described in `roles/<role>/README.md`. |
| `inventories/<ENV>/group_vars/all/main.yml` | Values shared across groups in one environment: `env_ntp_servers`, `env_banner_text`, `env_repo_base_url`. |
| `inventories/<ENV>/group_vars/all/vault.yml` | Secrets (ansible-vault encrypted). Same level as `main.yml`; roles read the `vault_*` keys by name. |
| `inventories/<ENV>/group_vars/<group>.yml` | Environment-specific settings for a group. |
| `playbooks/group_vars/<group>.yml` | Rules that must hold in **every** environment: the CIS ↔ `linux_common` handover, and the CIS exceptions for NAS, Harbor, RKE2 and SIEM hosts. Overrides inventory group_vars, so keep it small. |
| `inventories/<ENV>/terraform_<unit>.yml` | Host variables written by Terraform (address, data disks, virtual IP). Generated; never edit. |
| `inventories/<ENV>/host_vars/<host>.yml` | Per-host exceptions. |

The full map, including the Terraform-generated host variables, the precise precedence and every
vault key: [docs/variables.md](docs/variables.md).

Define the `linux_common_*` settings in `inventories/<ENV>/group_vars/linux.yml`, not only in
role defaults: the CIS play reads them and doesn't load the `linux_common` role.

## Control node requirements

- ansible-core 2.14 (Rocky 9 AppStream: `dnf install ansible-core`)
- Python `passlib` for the Python that ansible-core runs on (`dnf install python3-passlib`). The CIS role's
  `grub_hash` filter needs it. It's only used when a GRUB password is enabled, but without it every run
  prints `Skipping plugin (.../grub_hash.py), cannot load: No module named 'passlib'`.
- For Windows hosts: Python `pywinrm` (plus `pykerberos`/`requests-kerberos` if you use Kerberos)
- Network access to the hosts: SSH (22) for Linux, WinRM HTTPS (5986) for Windows
- Nothing from the internet: the collections and the CIS role are in this repository.

## Running

Always run from the `ansible/` directory (so `ansible.cfg` is used) and name the environment:

```sh
# Full run
ansible-playbook -i inventories/CRGS00 playbooks/site.yml --vault-id CRGS00@prompt

# One layer or role
ansible-playbook -i inventories/CRGS00 playbooks/linux_common.yml
ansible-playbook -i inventories/CRGS00 playbooks/site.yml --tags journald

# Only some hosts
ansible-playbook -i inventories/CRGS01 playbooks/site.yml --limit nas_servers
```

**Routine runs: `site_fast.yml`.** The CIS benchmark is the slowest part of a full run: hundreds of tasks,
rolled out in three batches (one host, a quarter, the rest) for lockout safety. `playbooks/site_fast.yml`
runs every other layer of `site.yml`, in the same order:

```sh
ansible-playbook -i inventories/lab playbooks/site_fast.yml --limit 'lb_app:rke2_app'
```

Use `site.yml` for a new host, after a change to the CIS settings, and regularly, so drift is
corrected. `site_fast.yml` stops on a Rocky host where CIS has never completed: `cis_rhel9.yml`
leaves a marker (`/var/lib/tuningfork/cis-applied`, roles/cis_safeguards) after each complete run.
Hosts hardened before the marker existed need one `site.yml` or `cis_rhel9.yml` run to get it.

Every role has a tag with its own name: `certificates`, `repositories`, `filesystems`, `cloud_init_cleanup`, `linux_common`, `cli_tools`,
`sssd_ad`, `windows_common`, `nas_server`, `database_server`, `harbor`, `kubectl`, `k8s_bastion`, `postfix_relay`,
`wazuh_server`, `siem_artifacts`, `load_balancer`, `rke2_server` (and `rke2_rancher` or `rke2_app` for each cluster's play). The CIS role uses `cis`, plus a tag per rule (e.g. `rule_5.1.1`) and per level
(`level1-server`).

Tags for one area across roles: `ntp`, `banner`, `ipv6`, `journald`, `prompt` (the common roles), and `firewall` (the firewall
tasks of `nas_server`, `database_server`, `harbor`, `wazuh_server` and `load_balancer`).

### Secrets

Each environment has `group_vars/all/vault.yml` with placeholder values. Fill it in and encrypt it
before committing:

```sh
ansible-vault encrypt --vault-id CRGS00@prompt inventories/CRGS00/group_vars/all/vault.yml
```

## Verification checklist (on the air-gapped control node)

These checks haven't been run yet. Run them on the control node:

1. `ansible-lint`, `yamllint .` and `scripts/check-no-requirement-ids.sh` (vendored content is excluded).
2. `ansible-inventory -i inventories/CRGS00 --graph` for each environment: check the group tree.
   `ansible-inventory -i inventories/CRGS00 --host <host>` shows the resolved variables.
3. `ansible-playbook -i inventories/CRGS00 playbooks/site.yml --syntax-check`
4. Connectivity: `ansible linux -i inventories/CRGS00 -m ping` and
   `ansible windows -i inventories/CRGS00 -m ansible.windows.win_ping`.
5. On a test host, `--check --diff` first, then a real run. Keep a console open to that host.
   While CIS runs, keep a second SSH session open, then log in from a third as a normal
   admin user and as the Ansible account.
6. Run again: the second run should report `changed=0` (except tasks that always run, such as CIS audit commands).
7. Data disks: `lsblk -f` and `findmnt` show each disk mounted where expected, `/etc/fstab` uses
   `UUID=` for them, a re-run of `playbooks/filesystems.yml` reports `changed=0`, CIS 1.1.2.x reports no
   changes, and after a reboot the mounts come back.
8. On a Rocky host: `chronyc sources`, `cat /etc/issue`, `sysctl net.ipv6.conf.all.disable_ipv6`,
   `systemd-analyze cat-config systemd/journald.conf`, and after a reboot `journalctl --list-boots`
   shows more than one boot.

## Adding things

**A new server role** (e.g. a web server):

1. `roles/<name>/` with `defaults/main.yml`, `tasks/main.yml`, `meta/main.yml` and a `README.md`
   (copy the sections of an existing one), and a row in [Role documentation](#role-documentation).
2. A group (e.g. `web_servers`) in every environment's `hosts.yml`, plus
   `inventories/<ENV>/group_vars/web_servers.yml`.
3. `playbooks/<name>.yml` targeting that group, imported from `playbooks/site_configure.yml` (which
   `site.yml` and `site_fast.yml` share).
4. If CIS would remove or mask something the role needs, set that exception in
   `playbooks/group_vars/<group>.yml` (see `nas_servers.yml`).

**A new environment**: copy an existing `inventories/CRGSxx` directory, replace the environment
name, hosts and values, and create a new vault for it.

**A new common task**: add a task file to the right common role, import it from that role's
`tasks/main.yml` with an `<area>_enabled` switch and a tag, and add its defaults. If CIS also
manages that area, add the handover to `playbooks/group_vars/rocky9.yml`.

## Conventions

The roles follow the same rules, so a reader who knows one role can find their way in another.

| Topic | Rule |
|---|---|
| Task names | `<Area> \| <what the task does>`, e.g. `Harbor \| Open the firewall`. |
| Handler names | The same prefix: `NTP \| Restart chronyd`. Handler names are shared across a play, so the prefix keeps two roles from clashing. |
| Modules | Always the full name (`ansible.builtin.copy`). Services: `ansible.builtin.systemd`. Packages: `ansible.builtin.dnf` in roles for Rocky 9, and `ansible.builtin.package` only in roles that run on the whole `linux` group (`linux_common`, `filesystems`). |
| Variables | Prefixed with the role name. Derived values that nobody should change go in `vars/main.yml`. |
| Package lists | A `<role>_packages` variable in the defaults, not a list inside a task. |
| Firewall | A `<role>_manage_firewall` switch, a `<role>_firewall_services` list where the role opens firewalld services, and the tag `firewall` on the firewall tasks. |
| Tags | Every task carries the tag of its role. Areas inside a role add their own tag. |
| Pre-checks | A role checks its settings first with `assert`, and the message names the variable and the file to set it in. |
| Secrets | In the vault as `vault_*` variables, read through a role default. Tasks that handle them use `no_log: true`. |
| Validation commands | Absolute paths: `validate: /usr/sbin/visudo -cf %s`. |
| Templates | New templates start with `# {{ ansible_managed }} (roles/<role>)`. |
| Defaults header | `defaults/main.yml` starts with what the role does and where to set its variables. |
| README | Every role has one, and a variable added to the defaults is added there too. |

## Updating vendored content

On an internet-connected machine:

- **Collections**: from `ansible/`, edit the versions in `requirements.yml`, then
  `rm -rf collections/ansible_collections && ansible-galaxy collection install -r requirements.yml -p collections`.
  Each version must support ansible-core 2.14 (see `requires_ansible` in the collection's `meta/runtime.yml`).
- **CIS role**: follow `roles/RHEL9-CIS/VENDORED.md`.

Commit the result and carry the repository into the air-gapped network.

## Vendored versions

| Content | Version | Note |
|---|---|---|
| RHEL9-CIS | 2.2.0 | Last release supporting ansible-core < 2.16; CIS benchmark v2.0.0 |
| ansible.posix | 1.6.1 | |
| community.general | 9.5.13 | |
| community.crypto | 2.26.9 | |
| ansible.windows | 2.4.0 | |
| community.windows | 2.2.0 | |

The collections' own `tests/` directories were removed (they aren't needed to run and contain
symlinks that break on Windows checkouts).
