# Harbor registry (container images and Helm charts)

Harbor is the registry for container images and Helm charts in each environment. It runs on the
`registry_servers` host under Docker Compose and was installed from Harbor's **offline installer**.
Clients reach it at **`https://registry.<domain>`** (lab: `https://registry.lab.local`), a DNS alias for the
host, or the host's own name (lab: the host is `registry.lab.local`).

```
docker pull registry.lab.local/library/nginx:1.27          # image: <registry>/<project>/<image>:<tag>
helm install web oci://registry.lab.local/charts/web --version 1.2.0
```

Harbor always puts a **project** in the path (`library`, `charts`, ...). `registry.lab.local/nginx:1.27`
without a project isn't possible. Use the public `library` project for shared base images.

The playbook is `playbooks/harbor.yml` (role `harbor`). Settings are in `inventories/<ENV>/group_vars/registry_servers.yml`,
and secrets in `inventories/<ENV>/group_vars/all/vault.yml`.

---

## 1. Files to download for the air-gapped mirror

Download these on an internet-connected machine, verify them there, and copy them to the mirror. The playbook
fetches them from the mirror only.

### Layout on the mirror

```
https://maestro/harbor/
└── v2.15.5/
    ├── harbor-offline-installer-v2.15.5.tgz          required (~700 MB, contains every Harbor image)
    ├── harbor-offline-installer-v2.15.5.tgz.sha256   recorded checksum (you create it)
    └── *.sigstore.json / *.asc                       signature material, kept for audit
https://maestro/helm/<version>/                      helm client (docs/kubernetes-clients.md)
https://maestro/rocky/repo/9/docker-ce-stable/       already mirrored (roles/repositories)
```

`https://maestro` is `env_repo_base_url` in `inventories/<ENV>/group_vars/all/main.yml` (one base URL per environment,
HTTPS: run `playbooks/certificates.yml` first so hosts trust the internal CA). The role downloads
`<env_repo_base_url>/harbor/<harbor_version>/harbor-offline-installer-<harbor_version>.tgz`.

### What to download

| File | Where from | Needed for |
|---|---|---|
| `harbor-offline-installer-vX.Y.Z.tgz` | https://github.com/goharbor/harbor/releases (assets of the release) | Harbor itself (all images included) |
| Signature for it: `….tgz.sigstore.json` (Cosign bundle, v2.15+) or `….tgz.asc` (GPG, older releases) | same release page | Proving the download is genuine |
| Docker CE packages `docker-ce`, `docker-ce-cli`, `containerd.io`, `docker-compose-plugin` (+ `docker-buildx-plugin`, `docker-ce-rootless-extras` as pulled by dnf) | https://download.docker.com/linux/rhel/9/x86_64/stable/ (synced into the existing `docker-ce-stable` mirror) | Running Harbor. `container-selinux` comes from Rocky AppStream |
| Helm client (optional here) | see [kubernetes-clients.md](kubernetes-clients.md): mirrored under `maestro/helm/<version>/` and installed on the Kubernetes bastion | Pushing charts |

Pick the newest **patch** release of a Harbor minor version that you can support, e.g. the latest v2.15.x, and set
`harbor_version` to it. Read the release notes for upgrade steps (section 6).

### Example: download and verify (internet-connected Linux machine)

```sh
VER=v2.15.5
mkdir -p harbor/$VER && cd harbor/$VER

BASE=https://github.com/goharbor/harbor/releases/download/$VER
curl -fLO $BASE/harbor-offline-installer-$VER.tgz
# v2.15 and later: Cosign bundle (check the asset name on the release page)
curl -fLO $BASE/harbor-offline-installer-$VER.tgz.sigstore.json
cosign verify-blob \
  --bundle harbor-offline-installer-$VER.tgz.sigstore.json \
  --certificate-identity-regexp '^https://github.com/goharbor/harbor/' \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  harbor-offline-installer-$VER.tgz
# Older releases: GPG instead
#   curl -fLO $BASE/harbor-offline-installer-$VER.tgz.asc
#   gpg --keyserver hkps://keyserver.ubuntu.com --receive-keys <key ID from Harbor's install docs>
#   gpg -v --verify harbor-offline-installer-$VER.tgz.asc

sha256sum harbor-offline-installer-$VER.tgz | tee harbor-offline-installer-$VER.tgz.sha256
```

Carry the `harbor/` directory into the air-gapped network (approved media transfer), and place it on the mirror
as `/harbor/` so that the layout above is served. On the air-gapped side, check it again:

```sh
cd /path/to/mirror/harbor/v2.15.5 && sha256sum -c harbor-offline-installer-v2.15.5.tgz.sha256
```

Put the hash into `inventories/<ENV>/group_vars/registry_servers.yml`:

```yaml
harbor_version: v2.15.5
harbor_installer_checksum: "sha256:<the 64-character hash>"
```

**Docker CE:** make sure the mirror sync of `docker-ce-stable` (EL9, x86_64) includes the packages listed above.
`dnf --repo docker-ce-stable list available` on any Rocky 9 host shows what the mirror serves.

**Trivy (later, optional):** the scanner needs its vulnerability databases, which are OCI artifacts
(`ghcr.io/aquasecurity/trivy-db:2` and `ghcr.io/aquasecurity/trivy-java-db:1`), downloaded with
`oras pull` and refreshed regularly (at least weekly to stay useful). See section 6.

---

## 2. Prerequisites (per environment)

1. **DNS.** `registry.<domain>` must resolve to the Harbor host. In lab the host itself is `registry.lab.local`,
   so an A record is enough. If the Harbor host has another name, add a CNAME instead. In AD DNS:
   ```powershell
   Add-DnsServerResourceRecordA -ZoneName "lab.local" -Name "registry" -IPv4Address 192.168.70.71
   # host with another name:
   # Add-DnsServerResourceRecordCName -ZoneName "lab.local" -Name "registry" -HostNameAlias "<host>.lab.local"
   ```
   The playbook stops if the name doesn't resolve to the host.
2. **Certificate.** The host's pre-generated certificate (`/srv/security/certificates/files/<env>/<host>/`, deployed
   by `playbooks/certificates.yml`) must cover **`registry.<domain>`**. In lab that's the host's own name
   (`lab.local/registry/registry.crt`). If the host has another name, add `DNS:registry.<domain>` as a subjectAltName.
   Harbor serves `host.fullchain.crt` / `host.key`. The playbook checks the name.
3. **Data disk** mounted at `/srv/harbor` (Terraform adds a 200 GB disk; `playbooks/filesystems.yml` mounts it).
   Size it for your images: Harbor needs at least 4 CPUs, 8 GB RAM and 160 GB of disk.
4. **AD (for `harbor_auth_mode: ldap_auth`)**:
   - LDAPS (636) on the DCs, with DC certificates issued by the internal CA (the CA the `certificates` role trusts),
     covering the domain name (`lab.local`) as well as the DC names. Harbor connects to `ldaps://lab.local:636`, so either DC can answer.
   - A read-only bind account, and the groups (lab names; set per environment in `registry_servers.yml`):
     ```powershell
     $base = "DC=lab,DC=local"; $ou = "OU=Groups,OU=Lab,$base"
     New-ADUser -Name "svc_harbor" -SamAccountName "svc_harbor" -Path "OU=Service Accounts,OU=Lab,$base" `
       -AccountPassword (Read-Host -AsSecureString "Password") -Enabled $true -PasswordNeverExpires $true `
       -CannotChangePassword $true -Description "Harbor LDAP bind (read-only)"
     New-ADGroup -Name "sg-lab-harbor-admins"     -GroupScope Global -GroupCategory Security -Path $ou
     New-ADGroup -Name "sg-lab-harbor-developers" -GroupScope Global -GroupCategory Security -Path $ou
     ```
     Domain users can read the directory by default, so the bind account needs no extra rights.
   - Set the DNs in `registry_servers.yml` (`harbor_ldap_base_dn`, `harbor_ldap_bind_dn`, `harbor_ldap_group_admin_dn`),
     and `vault_harbor_ldap_bind_password` in the vault.
5. **Secrets** in `inventories/<ENV>/group_vars/all/vault.yml` (then `ansible-vault encrypt` it):
   `vault_harbor_admin_password`, `vault_harbor_db_password`, `vault_harbor_ldap_bind_password` and
   `vault_harbor_robot_secrets` (one per robot: 8–128 characters with upper case, lower case and a digit).

---

## 3. Install and initialise

From `ansible/`:

```sh
ansible-playbook -i inventories/lab playbooks/harbor.yml --vault-id lab@prompt
```

(`site.yml` runs it last, after certificates, repositories, data disks and CIS.)

What the playbook does:

1. **Checks** the settings, that `registry.<domain>` resolves to the host, that the certificate covers it, and that no
   other Harbor version is installed.
2. **Docker**:
   - installs Docker CE and the Compose plugin from the mirror
   - sets log rotation in `/etc/docker/daemon.json`
   - enables IP forwarding (`/etc/sysctl.d/90-docker.conf`; CIS 3.3.1 is turned off for `registry_servers` in
     `playbooks/group_vars/registry_servers.yml`)
   - opens `https` in firewalld
3. **Install**:
   - downloads and checks the offline installer, unpacks it to `/opt/harbor/<version>/harbor`, and writes `harbor.yml`
   - writes `docker-compose.override.yml`, which makes harbor-core and jobservice trust the host's CA bundle (LDAPS to the DCs)
   - runs `install.sh` on the first run
   - on later runs, a changed `harbor.yml` runs `prepare` and recreates the containers
   - `harbor.service` starts Harbor in order at boot
4. **Initialise** through the Harbor API (every step only changes what differs):
   - waits until all components are healthy
   - sets **AD login** (LDAP mode) and tests the bind
   - creates the **projects** (`library` public, `charts` private) and gives AD groups their **roles**
   - creates **robot accounts** with the secrets from the vault
   - schedules weekly **garbage collection**
   - finally runs `docker login` against `registry.<domain>` as a robot, to prove TLS, DNS and the account

**Logins.** In LDAP mode:
- AD users (members of the groups given roles, or the admin group, lab: `sg-lab-harbor-admins`) log in to the UI with their AD username and
  password. The same applies to `docker login` and `helm registry login`.
- The **local `admin`** account keeps working as break-glass and is what Ansible uses.
- **Robot accounts** (`robot$k8s-pull`, `robot$ci-push`) are the local credentials for machines.

Harbor allows no other local users in LDAP mode. The auth mode can only be switched while no users other than
admin exist, which is why the playbook sets it on the first run.

---

## 4. Using the registry

### Trust the CA

Hosts that ran `playbooks/certificates.yml` already trust the internal CA (system trust store). Docker,
containerd and Helm on Rocky 9 use the system store. On other machines:
- **Docker:** `/etc/docker/certs.d/registry.lab.local/ca.crt` (the root CA file)
- **containerd** (Kubernetes nodes), `/etc/containerd/certs.d/registry.lab.local/hosts.toml`:
  ```toml
  server = "https://registry.lab.local"
  [host."https://registry.lab.local"]
    ca = "/etc/pki/ca-trust/source/anchors/lab.local-root-ca.pem"
  ```

Podman, Buildah and Skopeo use the system store, or `/etc/containers/certs.d/registry.lab.local/ca.crt`. Helm on
other machines takes `--ca-file <root CA>`. If you see `x509: certificate signed by unknown authority`, the client
doesn't trust the CA yet. Don't work around it with `insecure-registries` or `--insecure-skip-tls-verify`.

### Who can push where (lab defaults, `harbor_projects` in `registry_servers.yml`)

| Project | Visibility | Push | Pull |
|---|---|---|---|
| `library` (images) | public | `sg-all-users` (developer), `robot$ci-push` | anyone, no login |
| `charts` (Helm charts) | private | `sg-all-users` (developer), `robot$ci-push` | members, `robot$k8s-pull`, `robot$ci-push` |
| `rancher` (RKE2 and Rancher images) | private | Harbor administrators only | `robot$k8s-pull` |
| `mirror` (every other upstream image the clusters run) | private | Harbor administrators only | `robot$k8s-pull` |

Members of the admin group (`harbor_ldap_group_admin_dn`) are Harbor system administrators and can push anywhere.

### Where an image goes

| The image is | Project and path | Why |
|---|---|---|
| An RKE2 system image or a Rancher image (`rke2-images-all.linux-amd64.txt`, `rancher-images.txt`) | `rancher/<image>:<tag>`, e.g. `rancher/hardened-kubernetes:<tag>` | Fixed by RKE2 and Rancher: `system-default-registry` and `systemDefaultRegistry` put `rancher/` in front of every system image, and the nodes mirror `docker.io/rancher/...` there |
| Any other upstream image a cluster runs: monitoring, storage drivers, operators | `mirror/<source registry>/<path>:<tag>`, e.g. `mirror/quay.io/prometheus/prometheus:<tag>` | Keeps names unique and shows where each image came from. Only administrators push, so no user can replace a cluster image |
| An image the organisation builds | `library/<image>:<tag>` | Teams push it themselves (`sg-all-users`, `robot$ci-push`) |

Charts that pull from `mirror` point each image at `registry.<domain>/mirror/<source registry>/<path>`
in their values. The nodes mirror only `docker.io` (to `rancher`), so upstream names aren't
rewritten.

To copy an image that is already in Harbor to another project, without downloading it again, use
Harbor's copy API. A repository name with `/` is written with `%252F` in the URL:

```sh
curl -u admin -X POST \
  "https://registry.lab.local/api/v2.0/projects/mirror/repositories/quay.io%252Fprometheus%252Fprometheus/artifacts?from=library/quay.io/prometheus/prometheus:v3.16.0-distroless"
```

**Logging in:**
- AD users log in with their sAMAccountName and AD password.
- Robot accounts log in as `robot$<name>`, with the secret from `vault_harbor_robot_secrets`. Quote the name in the shell (`'robot$ci-push'`).
- Harbor reads AD group membership at login. After someone is added to a group, they must log out and log in again.

### Images

Names follow `registry.lab.local/<project>/<repository>:<tag>`. The repository is created on first push and may
have several levels (`library/team-a/myapp`).

```sh
docker login registry.lab.local                     # AD user
echo "$CI_PUSH_SECRET" | docker login registry.lab.local -u 'robot$ci-push' --password-stdin   # CI

docker build -t registry.lab.local/library/myapp:1.0 .
docker push registry.lab.local/library/myapp:1.0

docker tag myapp:1.0 registry.lab.local/library/myapp:1.0        # an image that already exists locally
docker push registry.lab.local/library/myapp:1.0

docker pull registry.lab.local/library/myapp:1.0    # library is public: no login needed to pull
curl -s https://registry.lab.local/v2/library/myapp/tags/list
```

### Kubernetes

Public projects (`library`) need no credentials. For private projects, use the `k8s-pull` robot:

```sh
kubectl create secret docker-registry harbor-pull -n <namespace> \
  --docker-server=registry.lab.local --docker-username='robot$k8s-pull' --docker-password='<secret>'
```

Then reference it with `imagePullSecrets: [{name: harbor-pull}]`, or attach it to the namespace's default service account.
Images in manifests are written as `registry.lab.local/<project>/<image>:<tag>`.

### Helm charts (OCI)

Harbor 2.8+ stores charts as OCI artifacts (Helm 3.8+ required). `helm repo add`, `helm search` and `index.yaml`
aren't supported. A chart `web` version `1.2.0` is stored as `registry.lab.local/charts/web:1.2.0`. Helm takes
the repository name from the chart name and the tag from the chart version, so give `helm push` only the project path.

```sh
helm registry login registry.lab.local               # AD user
echo "$CI_PUSH_SECRET" | helm registry login registry.lab.local -u 'robot$ci-push' --password-stdin   # CI

helm package ./web                                   # -> web-1.2.0.tgz
helm push web-1.2.0.tgz oci://registry.lab.local/charts
helm show chart oci://registry.lab.local/charts/web --version 1.2.0
helm install web oci://registry.lab.local/charts/web --version 1.2.0
```

Argo CD: add a Helm repository of type OCI, URL `registry.lab.local/charts`, user `robot$k8s-pull`. Flux: a
`HelmRepository` with `type: oci`, `url: oci://registry.lab.local/charts` and a `secretRef` holding the
`robot$k8s-pull` credentials.

### Loading images and charts

The registry has no internet access. Images and charts are downloaded on an internet-connected
machine, carried in through your approved media and process, and put on the mirror (`/repo` on
maestro, served as `https://maestro`). **`roles/harbor_content` then loads them into Harbor at the end
of every registry deployment**: `playbooks/harbor.yml` imports `playbooks/harbor_content.yml`. Guide
and options: [roles/harbor_content/README.md](../roles/harbor_content/README.md).

**Layout on the mirror** (lab, 2026-11):

```
/repo/
├── rancher/server/v2.15.3/          rancher_images_v2.15.3.tar.gz + .txt     → rancher/<image>
├── rancher/rke2/v1.36.5+rke2r1/     rke2-images.linux-amd64.tar.gz + .txt    → rancher/<image> (standalone mode)
├── kube-prometheus-stack/v93.9.0/   kube-prometheus-stack-93.9.0.tar.gz + .txt → mirror/<source registry>/<path>
├── cert-manager/v1.21.3/            cert-manager-v1.21.3.tgz + .txt          → mirror/...
├── trust-manager/v0.26.0/           trust-manager.v0.26.0.tgz + .txt         → mirror/...
├── csi-driver-nfs/v4.13.6/          csi-driver-nfs-v4.13.6.tgz + .txt        → mirror/...
├── helm/charts/<name>/<name>-<version>.tgz                                   → oci://registry.<domain>/charts/<name>
└── helm/v4.3.1/helm-v4.3.1-linux-amd64.tar.gz                                (the loader's helm)
```

Each set is pinned in `inventories/<ENV>/group_vars/registry_servers.yml`
(`harbor_content_image_sets`): its folder, file names and the sha256 of the archive and the list.
`harbor_content_load` picks the sets for the deployment mode, and `harbor_content_charts` pins each
chart's file, `Chart.yaml` version and sha256.

**Making a new image set** (internet side, with Docker and Rancher's scripts from the Rancher release
page, e.g. `https://github.com/rancher/rancher/releases/download/v2.15.3/`):

1. Write the image list, one image per line:
   - Rancher's set: the release's `rancher-images.txt`, lines like `rancher/<image>:<tag>`;
   - an application set: full references, such as `quay.io/jetstack/cert-manager-controller:v1.21.3`
     or `docker.io/grafana/grafana:13.3.1-distroless`, never the short `grafana/grafana`. The image
     lands at `mirror/<the line>`, which is where Terraform points the charts.

   To find a chart's images:
   ```sh
   helm template x <chart>.tgz -f my-values.yaml | grep -oE 'image: *"?[^" ]+' | awk '{print $2}' | tr -d '"' | sort -u
   ```
2. Save it: `./rancher-save-images.sh --image-list <set>.txt --images <set>.tar.gz`.
3. Hash both: `sha256sum <set>.tar.gz <set>.txt`.
4. Inside, put both in a new versioned folder under `/repo`, and add the set and its two hashes to
   `harbor_content_image_sets`, plus its name to `harbor_content_load`.
5. Run `playbooks/harbor.yml`, or `playbooks/harbor_content.yml` on its own.

A new chart goes in `/repo/helm/charts/<name>/`, with an entry in `harbor_content_charts`: `file`,
the `version` exactly as in its `Chart.yaml` (`tar -xzOf <tgz> <name>/Chart.yaml | grep ^version`),
and its sha256.

`docker save` keeps one architecture and gives images new digests. That is fine for images referred
to by tag. If a chart pins an image by digest (ingress-nginx does this), clear the digest in the values
(e.g. `controller.image.digest=""`).

**By hand (fallback):** on a host with Docker that trusts the internal CA, logged in as a Harbor
administrator:

```sh
docker login registry.lab.local
./rancher-load-images.sh --image-list rancher_images_v2.15.3.txt --images rancher_images_v2.15.3.tar.gz \
  --registry registry.lab.local
./rancher-load-images.sh --image-list cert-manager-v1.21.3.txt --images cert-manager-v1.21.3.tgz \
  --registry registry.lab.local/mirror
helm registry login registry.lab.local
helm push cert-manager-v1.21.3.tgz oci://registry.lab.local/charts
```

The script doesn't stop on errors, so read its output. Its lines must already carry the project:
`docker.io/rancher/...` (RKE2's list) would go to a project called `docker.io`.

**An image for the organisation's own use** (`library`): `docker pull`, `docker save` and carry the
file in; then `docker load`, `docker tag … registry.lab.local/library/<path>:<tag>` and `docker push`.
Keep the upstream path below `library` (`registry.lab.local/library/ingress-nginx/controller`).
`skopeo copy --all` (to an `oci-archive:`) keeps every architecture and the digest, if a manifest
pins one.

### Troubleshooting pushes and pulls

| Error | Cause |
|---|---|
| `unauthorized` / `401` / `failed to authorize` | Not logged in, or the account has no push role in the project. Check the user's AD groups (`id <user>` on a joined host) and log in again. |
| `denied: requested access to the resource is denied` | The project doesn't exist, or the name has no project (`registry.lab.local/myapp`). |
| `x509: certificate signed by unknown authority` | The client doesn't trust the internal CA (see *Trust the CA*). |
| `helm repo add` fails | Expected: charts are served over OCI only. |
| Pods in `ErrImagePull` after `helm install` | An image is missing from Harbor, or the values still point upstream. Compare `kubectl get pods -o yaml \| grep image:` with **Projects → library**. |

### Projects, groups, robots

Change `harbor_projects` and `harbor_robots` in `registry_servers.yml` and rerun the playbook. New projects,
group roles and robots are added. Removing an entry doesn't delete anything in Harbor (delete it in the UI).
Existing robots keep their permissions and secret; to change them, delete the robot in the UI and rerun.

---

## 5. Day-to-day

| Task | How |
|---|---|
| Status | `cd /opt/harbor/<version>/harbor && docker compose ps`; `systemctl status harbor` |
| Logs | `/var/log/harbor/*.log` (core, registry, jobservice, proxy, ...) |
| Health | `curl https://registry.lab.local/api/v2.0/health` |
| Restart | `systemctl restart harbor` |
| Disk use | `du -sh /srv/harbor/data/*`; garbage collection runs weekly (Administration → Clean Up) |
| LDAP test | Administration → Configuration → Authentication → Test LDAP Server |

---

## 6. Maintenance

**Backups.** Stop Harbor for a consistent copy, or dump the database online:
```sh
docker exec harbor-db pg_dumpall -U postgres > /srv/harbor/backup/harbor-db-$(date +%F).sql
# plus the data directory: /srv/harbor/data (registry blobs, secrets, certificates)
```
Keep `harbor.yml` and the vault: the database password and the `secretkey` in `/srv/harbor/data/secret/` are
needed for a restore.

**Upgrading** (never automatic; the playbook stops if `harbor_version` differs from the installed version):
1. Mirror the new offline installer (section 1). Read its release notes.
2. Back up (above), then `systemctl stop harbor`.
3. Migrate `harbor.yml` with the new version's `prepare` image:
   `docker run -it --rm -v /:/hostfs goharbor/prepare:<new version> migrate -i /opt/harbor/<old>/harbor/harbor.yml`
   (load the new images first with `docker load -i harbor.<new version>.tar.gz` from the unpacked installer).
4. Set `harbor_version` and `harbor_installer_checksum`, remove `/opt/harbor/.installed-version`, and run the playbook.
   It installs the new version with the same data directory. `install.sh` performs the database schema migration.
5. Check health, log in, pull an image. Then remove `/opt/harbor/<old>`.

**Rotating secrets:**
- *admin password*: change it in the UI (or `PUT /api/v2.0/users/1/password`), then update `vault_harbor_admin_password`.
  `harbor.yml` only uses it on the very first start.
- *robot secret*: in the UI, *Robot Accounts → Refresh secret*, then update the vault and the clients.
- *LDAP bind password*: change it in AD and the vault, then rerun the playbook (it updates Harbor's configuration
  when other LDAP settings change). Otherwise set it in the UI.

**Enabling Trivy:**
1. Mirror the DB artifacts: `oras pull ghcr.io/aquasecurity/trivy-db:2` and `oras pull ghcr.io/aquasecurity/trivy-java-db:1` (each gives a `db.tar.gz`).
2. Set `harbor_with_trivy: true` and rerun (with the version marker removed, or run `./prepare --with-trivy` and recreate).
3. Unpack the databases into `/srv/harbor/data/trivy-adapter/trivy/db/` and `.../java-db/` (owned by uid 10000).
   Repeat the download and unpack at least weekly. Harbor is configured with `skip_update: true`, so it never
   tries to reach the internet.

**Troubleshooting:**
- *Login with an AD user fails*: check `harbor_ldap_filter`, and the user's group membership. Run the LDAP test in the UI.
  Check `/var/log/harbor/core.log` for `x509` errors, which mean the DC certificate isn't trusted or doesn't cover the URL name.
- *`x509: certificate signed by unknown authority` on clients*: the client doesn't trust the internal CA (section 4).
- *`docker pull` times out from other hosts*: firewalld (`firewall-cmd --list-services`) and
  `sysctl net.ipv4.ip_forward` (must be 1).
