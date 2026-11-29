# harbor_content

Loads container images and Helm charts from the mirror (`https://maestro`) into Harbor, at the end of
the registry deployment. `playbooks/harbor.yml` imports `playbooks/harbor_content.yml` after the
`harbor` role, so Harbor is installed, healthy and has its projects by then. The play also runs on
its own:

```sh
ansible-playbook -i inventories/lab playbooks/harbor_content.yml
ansible-playbook -i inventories/lab playbooks/harbor.yml --tags harbor_content
```

Settings: `harbor_content_*` in `inventories/<ENV>/group_vars/registry_servers.yml`. Every option is
described at the top of [defaults/main.yml](defaults/main.yml). Mirror layout and downloads:
[docs/harbor.md](../../docs/harbor.md), "Loading images and charts".

## Deployment modes

Each environment picks its image sets in `harbor_content_load`:

| Mode | Sets |
|---|---|
| A standalone RKE2 app cluster (one or three nodes) | `rke2`, `cert-manager`, `trust-manager`, `csi-driver-nfs`, `kube-prometheus-stack` |
| The Rancher cluster, Rancher Server and the app cluster (lab) | `rancher` instead of `rke2`. Its list holds every RKE2 image too. |

## What it does

1. **Checks before anything is downloaded:**
   - the settings: every chosen set has its folder, archive, list and both sha256;
   - Harbor's health;
   - the target projects exist.
2. **Installs the helper** `/usr/local/sbin/harbor-content-load`, and helm from the mirror into
   `/usr/local/lib/harbor-content/helm/<version>/` (not on PATH).
3. **Logs in to Harbor as admin:** the Docker and helm logins and the API login sit in
   `/srv/harbor/content-staging/auth`, which is removed at the end of every run, even a failed one.
4. **Loads each set:**
   - a marker in `/srv/harbor/content-loaded/` means the set was loaded; it is skipped with no download;
   - otherwise the list is downloaded with its checksum, and the helper asks Harbor which images
     are missing;
   - if any are missing:
     - it checks free space in `/var/lib/containerd` and `/srv`;
     - it downloads the archive with its checksum;
     - `docker load` loads it;
     - each missing image is tagged and pushed;
     - everything it added to the local image store is removed again.
   - Then it writes the marker.
5. **Pushes each chart** Harbor doesn't have at the pinned version: download with checksum, check
   name and version against `Chart.yaml`, then `helm push` to `oci://registry.<domain>/charts`.

The second run makes no download and reports `changed=0`. To check every image in Harbor again (after
deleting one, for example), run with `-e harbor_content_verify=true`: only what is missing is pushed.

## Image names

The helper names images as Rancher's `rancher-load-images.sh` (v2.15.3) does:

| List line | `registry_path` | Pushed as |
|---|---|---|
| `rancher/rancher:v2.15.3` | `""` | `registry.<domain>/rancher/rancher:v2.15.3` |
| `busybox` (no `/`) | `""` | `registry.<domain>/rancher/busybox:latest` |
| `docker.io/rancher/hardened-etcd:<tag>` with `strip_prefix: docker.io/` | `""` | `registry.<domain>/rancher/hardened-etcd:<tag>` |
| `quay.io/jetstack/cert-manager-controller:v1.21.3` | `mirror` | `registry.<domain>/mirror/quay.io/jetstack/cert-manager-controller:v1.21.3` |

The first part of each pushed path must be an existing project, or nothing in the set is pushed.
Digest references (`image@sha256:…`) and Rancher's OCI chart lines (`rancher/charts/…`) are refused.
Push charts through `harbor_content_charts` instead.

What differs from `rancher-load-images.sh`:
- it skips images Harbor already has;
- it stops on the first error;
- it logs in, and removes what it loaded;
- it doesn't make Windows manifests.

## Disk space

With Docker's containerd image store, `docker load` fills `/var/lib/containerd`. A loaded archive
takes about 4 times its compressed size. On maestro, the 14 GB Rancher set plus the application sets
took 57 GB. The check asks for the archive size times `harbor_content_space_factor` (4.5), unless a
set has `load_space_gb`. The Rancher set needs about 63 GB free, so the registry VM's
`/var/lib/containerd` disk must be 100 GB (`terraform/_envcommon/roles/registry.hcl`).

## Notes

- `docker save` keeps one architecture (amd64) and gives images new digests. RKE2, Rancher and these
  charts refer to images by tag. A chart that pins an image by digest needs the digest cleared in its
  values.
- Pushes use the local `admin`, because only administrators may push to `rancher` and `mirror`.
- If Harbor's data is wiped but `/srv/harbor/content-loaded` survives, run once with
  `harbor_content_verify=true`.
