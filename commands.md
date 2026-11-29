# Commands to run in the air-gapped environment

Claude writes here the commands it needs run on maestro or another air-gapped host, and the user
pulls the repository, runs them and pastes the output back. Once a set has been run, the next set
replaces it: git history keeps the old ones.

Run from `/srv/tuningfork` on maestro, as root, unless a step says otherwise.

---

## 2026-11-29: load images and charts into Harbor (roles/harbor_content), first test

**Why:** `playbooks/harbor.yml` now ends by loading the images and charts from the mirror into
Harbor (`playbooks/harbor_content.yml`). Lab loads the sets `rancher`, `cert-manager`,
`trust-manager`, `csi-driver-nfs` and `kube-prometheus-stack`, and the five charts. Background:
[ansible/roles/harbor_content/README.md](ansible/roles/harbor_content/README.md).

**Before the rebuild:** `/var/lib/containerd` on the registry VM is still 20 GB. If Harbor already
has every Rancher image (you loaded them by hand), the 14 GB archive isn't downloaded at all.
If some are missing, the run stops at "Check there is room to load set rancher" before
downloading. That is expected until the disk is 100 GB.

### 1. Pull and lint

I couldn't lint on my side (no Python on this machine), so this is the first lint of the new role.

```sh
cd /srv/tuningfork && git pull
cd ansible
yamllint . && ansible-lint && scripts/check-no-requirement-ids.sh
```

### 2. Helm's settings

The role points helm at its own temporary folders through `HELM_REGISTRY_CONFIG`,
`HELM_CONFIG_HOME`, `HELM_CACHE_HOME` and `HELM_DATA_HOME`. This checks that helm v4.3.1 still
reads them. Run it on `mgmt.lab.local`, where helm v4.3.1 is installed:

```sh
helm version --short
helm env | grep -E 'HELM_(REGISTRY_CONFIG|CONFIG_HOME|CACHE_HOME|DATA_HOME)'
```

### 3. First run

The harbor role should report `changed=0`; the content tasks push whatever Harbor lacks and write
a marker for each set.

```sh
ansible-playbook -i inventories/lab playbooks/harbor.yml -v 2>&1 | tee /root/harbor-content-run1.log | tail -5
grep -oE 'summary total=[0-9]+ missing=[0-9]+ pushed=[0-9]+|TASK \[harbor_content : Harbor content \| (Load, tag|Push to Harbor)[^]]*|FAILED.*|fatal.*' \
  /root/harbor-content-run1.log
```

### 4. Second run: must report `changed=0`, with no downloads

```sh
ansible-playbook -i inventories/lab playbooks/harbor.yml 2>&1 | tail -5
```

### 5. Spot checks, from maestro

```sh
for i in rancher/rancher:v2.15.3 mirror/quay.io/jetstack/cert-manager-controller:v1.21.3 \
         mirror/docker.io/grafana/grafana:13.3.1-distroless mirror/registry.k8s.io/sig-storage/nfsplugin:v4.13.6; do
  docker manifest inspect registry.lab.local/$i >/dev/null && echo "OK  $i" || echo "MISSING  $i"
done
ansible -i inventories/lab registry_servers -b -m ansible.builtin.shell \
  -a 'ls /srv/harbor/content-loaded/; ls -A /srv/harbor/content-staging; df -h /var/lib/containerd /srv'
```

`docker manifest inspect` needs `docker login registry.lab.local` on maestro first (the `rancher`
and `mirror` projects are private). The staging folder should be empty.

### 6. Optional: re-push one deleted image

Delete trust-manager's image in Harbor's UI (**Projects → mirror → quay.io/jetstack/trust-manager →
v0.26.0 → Delete**), then:

```sh
ansible-playbook -i inventories/lab playbooks/harbor_content.yml -e harbor_content_verify=true -v 2>&1 \
  | grep -oE 'summary total=[0-9]+ missing=[0-9]+ pushed=[0-9]+|changed=[0-9]+'
```

Only that image should be pushed again (`pushed=1` for trust-manager, `pushed=0` elsewhere).

**Paste back:** steps 1 and 2, the grep and the recap of step 3, the recap of step 4, and step 5.
