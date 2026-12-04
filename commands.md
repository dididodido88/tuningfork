# Commands to run in the air-gapped environment

Claude writes here the commands it needs run on maestro or another air-gapped host, and the user
pulls the repository, runs them and pastes the output back. Once a set has been run, the next set
replaces it: git history keeps the old ones.

Run from `/srv/tuningfork` on maestro, as root, unless a step says otherwise.

---

## 2026-11-29: why ansible-lint doesn't read `.ansible-lint-ignore`

**Why:** the Harbor loader test passed (second run `changed=0`, verify run pushed only the deleted
image). The lint run failed on three findings outside the new role:

- the wipefs task in `roles/filesystems/tasks/volume.yml` (no-handler). It now has an inline noqa.
- rsync in `roles/filesystems/tasks/volume.yml` and curl in `roles/siem_artifacts/tasks/curl_one.yml`
  (command-instead-of-module). Both are listed in `ansible/.ansible-lint-ignore`, but ansible-lint
  reported them as fatal, so it isn't reading that file.

Where ansible-lint looks for its ignore file, and how it matches paths, changes between versions.
This finds out what this version does before I change anything.

### 1. Version and options

```sh
cd /srv/tuningfork && git pull
cd ansible
ansible-lint --version
ansible-lint --help | grep -iE -A2 'ignore|project'
```

### 2. What it loads

```sh
ansible-lint -v 2>&1 | grep -iE 'ignore|project|config|Finished'
```

### 3. Only if step 1 lists an `-i` / `--ignore-file` option

```sh
ansible-lint -i .ansible-lint-ignore 2>&1 | tail -3
```

**Paste back:** all the output of steps 1 to 3.

---

## 2026-11-30: Terraform placement per unit (no change expected)

**Why:** each unit under `terraform/live/<ENV>/` now sets its own `node_name` and `datastore_id`,
prefilled with the values from `env.hcl`. The two cluster units have one `servers` entry per node
(address, node, storage). The values equal the old defaults, so a plan of each unit already
deployed must show **no changes**. Background: `terraform/README.md`, "Placement".

Run on the machine that runs Terraform, with `PROXMOX_VE_API_TOKEN` exported:

```sh
cd /srv/tuningfork/terraform/live/lab
for u in */; do u=${u%/}
  (cd "$u" && terragrunt plan -detailed-exitcode -lock=false >"/root/plan-$u.log" 2>&1; echo "$u exit=$?")
done
grep -hE 'will be (updated|destroyed|created)|must be replaced|^Error|Plan:' /root/plan-*.log
```

`exit=0` means no changes. `exit=2` means changes: paste that unit's lines. A unit not deployed yet
shows only creates, which is expected. `exit=1` is an error.

**Paste back:** the `exit=` lines and the grep.

---

## 2026-12-01: sentinel, run until `changed=0`

**Why:** the run after the CIS and filesystems fixes completed with no failures, but
`changed=174`: the earlier runs stopped before the SIEM roles, so this was the first complete
run. The next one must report `changed=0`.

```sh
cd /srv/tuningfork/ansible
ansible-playbook -i inventories/lab playbooks/site.yml --limit sentinel.lab.local 2>&1 \
  | tee /root/sentinel-run3.log | grep -E '^(fatal|failed)|FAILED|PLAY RECAP' -A2
grep -B1 '^changed:' /root/sentinel-run3.log | grep '^TASK' | sort | uniq -c
```

**Paste back:** the recap, and the `TASK` lines from the second grep (the tasks that changed).


---

## 2026-12-02: `site_fast.yml`, a routine run without CIS

**Why:** a full `site.yml` takes too long, mostly because of the CIS benchmark (hundreds of tasks,
rolled out in three batches). `playbooks/site_fast.yml` runs every other layer in the same order.
`site.yml` now imports `site_prepare.yml`, `cis_rhel9.yml` and `site_configure.yml`, and
`site_fast.yml` the same two files without CIS, so the layer list exists once. So that a routine run
never configures an unhardened host, `cis_rhel9.yml` leaves a marker
(`/var/lib/tuningfork/cis-applied`) after each complete run, and `site_fast.yml` stops on a Rocky
host without it. The existing hosts don't have the marker yet: one CIS run gives it to them.

### 1. Pull, lint, syntax check

```sh
cd /srv/tuningfork && git pull
cd ansible
yamllint . && ansible-lint && scripts/check-no-requirement-ids.sh
ansible-playbook -i inventories/lab playbooks/site.yml --syntax-check
ansible-playbook -i inventories/lab playbooks/site_fast.yml --syntax-check
```

### 2. The guard stops a host without the marker (changes nothing)

```sh
ansible-playbook -i inventories/lab playbooks/site_fast.yml --limit node01.lab.local 2>&1 \
  | grep -E 'no CIS marker|PLAY RECAP' -A2
```

Expect `failed=1` with "has no CIS marker".

### 3. One CIS run gives every Rocky host its marker (slow, once)

```sh
ansible-playbook -i inventories/lab playbooks/cis_rhel9.yml 2>&1 | tee /root/cis-marker.log | tail -20
ansible -i inventories/lab rocky9 -b -m ansible.builtin.command -a 'cat /var/lib/tuningfork/cis-applied'
```

### 4. A timed routine run

```sh
time ansible-playbook -i inventories/lab playbooks/site_fast.yml --limit 'lb_app:rke2_app' 2>&1 | tail -8
```

Must report `changed=0`. Compare the time with the earlier full run of the same hosts (about 14
minutes).

**Paste back:** the lint and syntax output, the recaps of steps 2 and 3, the marker lines, and
step 4's recap and time.

---

## 2026-12-02: SIEM dashboards, step 0: what this Wazuh and Grafana expect (read-only)

**Why:** you chose, for sentinel:
- Wazuh: alerts for the CIS audit keys, **and** every raw event (journal and audit) searchable,
  kept 7 days;
- Grafana: community dashboards (pinned like other SIEM artifacts) plus dashboards written here.

What decides the code is version-specific: how Filebeat ships archives in Wazuh 4.14, which fields
the audit decoder fills, whether the indexer has the retention (ISM) plugin, and how the community
dashboards name their data source. Nothing below changes anything. Passwords are typed at curl's
prompt, never pasted here.

### 1. On sentinel, as root: Filebeat and the archives

```sh
grep -n -B2 -A4 'archives' /etc/filebeat/filebeat.yml
ls /usr/share/filebeat/module/wazuh/
cat /usr/share/filebeat/module/wazuh/archives/manifest.yml /usr/share/filebeat/module/wazuh/archives/config/*.yml
grep -n -A4 '"index_patterns"' /etc/filebeat/wazuh-template.json
du -sh /var/ossec/logs/archives; ls -l /var/ossec/logs/archives/$(date +%Y)/$(date +%b)/ | tail -5
df -h /var/lib/wazuh-indexer /var/ossec
```

### 2. On sentinel: what the audit decoder gives (field names and keys only, no event contents)

```sh
grep -n 'audit-keys\|audit.key\|<list' /var/ossec/ruleset/rules/0365-auditd_rules.xml | head -30
cat /var/ossec/etc/lists/audit-keys
tail -n 20000 /var/ossec/logs/archives/archives.json | jq -c 'select(.decoder.name == "auditd") | .data.audit | keys' | sort | uniq -c | sort -rn | head -5
tail -n 20000 /var/ossec/logs/archives/archives.json | jq -r 'select(.decoder.name == "auditd") | .data.audit.key // "-"' | sort | uniq -c | sort -rn
tail -n 20000 /var/ossec/logs/archives/archives.json | jq -r '.decoder.name // "-"' | sort | uniq -c | sort -rn | head -15
```

### 3. On sentinel: indexer plugins, index patterns and the dashboard version

```sh
curl -sk -u admin 'https://127.0.0.1:9200/_cat/plugins?h=component' | sort -u
curl -sk -u admin 'https://127.0.0.1:9200/_cat/indices/wazuh-*?h=index,docs.count,store.size&s=index' | tail -10
curl -sk -u admin 'https://127.0.0.1:9200/_plugins/_ism/policies' | jq -r '.policies[]?.policy.policy_id'
grep -m1 '"version"' /usr/share/wazuh-dashboard/package.json
curl -sk -u admin 'https://127.0.0.1/api/saved_objects/_find?type=index-pattern&fields=title' | jq -r '.saved_objects[].attributes.title'
```

Each `curl` asks for the `admin` password (`vault_wazuh_indexer_admin_password`).

### 4. Downloads, on an internet machine (a list, not a script)

Two community dashboards for Grafana. On each page, pick the latest revision, use
"Download JSON", and note the revision number:

| Dashboard | Page | Put on the mirror as |
|---|---|---|
| Node Exporter Full (OS metrics of every host) | https://grafana.com/grafana/dashboards/1860 | `/repo/grafana/dashboards/node-exporter-full-rev<N>.json` |
| Proxmox via Prometheus (prometheus-pve-exporter) | https://grafana.com/grafana/dashboards/10347 | `/repo/grafana/dashboards/proxmox-via-prometheus-rev<N>.json` |

Also check each dashboard's licence (its page links to the source repository) and tell me what it
is. Then, on maestro:

```sh
cd /repo/grafana/dashboards
sha256sum *.json
for f in *.json; do echo "== $f"; jq -c '.__inputs // [] | map({name, type, pluginId})' "$f"
  grep -o '"uid": *"[$][^"]*"' "$f" | sort | uniq -c; jq -r '.schemaVersion' "$f"; done
```

**Paste back:** the output of steps 1 to 4, and the two licences.


---

## 2026-12-02: idle shell timeout of 6 hours

**Why:** you asked for a 6-hour SSH inactivity timeout. On the Rocky hosts that's the CIS idle
shell timeout, `TMOUT` in `/etc/profile.d/tmout.sh` (15 minutes until now). It's now
`rhel9cis_shell_session_timeout: 21600` in `ansible/playbooks/group_vars/rocky9.yml`, for every
environment. Only that CIS control runs here, so this is quick. `TMOUT` is read-only in a shell,
so sessions already open keep 15 minutes: log in again to get 6 hours.

```sh
cd /srv/tuningfork && git pull
cd ansible
yamllint . && ansible-lint && scripts/check-no-requirement-ids.sh
ansible-playbook -i inventories/lab playbooks/cis_rhel9.yml --tags rule_5.4.3.2 2>&1 | tail -20
ansible-playbook -i inventories/lab playbooks/cis_rhel9.yml --tags rule_5.4.3.2 2>&1 | tail -20
ansible -i inventories/lab rocky9 -b -m ansible.builtin.command -a 'grep -h TMOUT= /etc/profile.d/tmout.sh'
```

The first run changes `tmout.sh` on each host; the second must report `changed=0`. Each host
must show `TMOUT=21600`. In a new SSH session, `echo $TMOUT` shows `21600`.

**Paste back:** both recaps and the grep output.

---

## 2026-12-02: Docker CE on the k8s bastion (mgmt)

**Why:** you asked for Docker CE on the `k8s_bastions` hosts, with the AD group of the bastion's
Kubernetes users using it without sudo, and IP forwarding on. The `k8s_bastion` role now installs
docker-ce, docker-ce-cli, containerd.io, buildx and Compose from the mirror's `docker-ce-stable`
repository, as Harbor does. It gives the socket `/run/docker.sock` to `k8s_bastion_docker_group`
(lab: `sg-lab-k8s-users`) with a `docker.socket` drop-in holding the group's numeric GID, because
systemd sets up the socket early in boot, before sssd can answer a group name. CIS 3.3.1 is off for
`k8s_bastions` and `/etc/sysctl.d/90-docker.conf` sets forwarding to 1.

### 1. Pull, lint, syntax check

```sh
cd /srv/tuningfork && git pull
cd ansible
yamllint . && ansible-lint && scripts/check-no-requirement-ids.sh
ansible-playbook -i inventories/lab playbooks/k8s_bastion.yml --syntax-check
```

### 2. Check what the drop-in relies on (read-only)

The drop-in only works if Docker's service takes its socket from `docker.socket` (`-H fd://`), as
on Harbor's host, which runs the same packages. And the mirror must have buildx and Compose, and
the AD group must resolve with a GID on mgmt.

```sh
ansible -i inventories/lab registry_servers -b -m ansible.builtin.shell \
  -a 'rpm -q docker-ce; systemctl cat docker.socket docker.service | grep -E "^# /|ListenStream|SocketGroup|SocketMode|^ExecStart|Requires|BindsTo"'
ansible -i inventories/lab k8s_bastions -b -m ansible.builtin.shell \
  -a 'dnf -q --repo docker-ce-stable list --available docker-ce docker-buildx-plugin docker-compose-plugin containerd.io | tail -n +2 | sort -V | tail -8; getent group sg-lab-k8s-users | cut -d: -f1,3'
```

**Stop here and paste the output** if `ExecStart` isn't `dockerd -H fd:// ...` or the socket isn't
`/run/docker.sock` with `SocketGroup=docker`: the drop-in would need a different approach.

### 3. The containerd disk (Terraform, then the filesystems play)

The bastion profile (`terraform/_envcommon/roles/bastion.hcl`, every environment) now has a third
data disk, 100 GB xfs at `/var/lib/containerd`, as on the registry: with Docker's containerd image
store, images and their layers live there instead of filling `/var`. The plan must show only the
new disk (scsi3) added in place, not a replaced VM:

```sh
cd /srv/tuningfork/terraform/live/lab/mgmt
terragrunt plan -no-color 2>&1 | grep -E "^ *[-+~]|# |Plan:|forces replacement"
terragrunt apply
cd /srv/tuningfork/ansible
grep -B3 /var/lib/containerd inventories/lab/terraform_mgmt.yml
ansible -i inventories/lab k8s_bastions -b -m ansible.builtin.shell -a "lsblk -o NAME,SIZE,TYPE,MOUNTPOINT"
```

If Docker is already installed on mgmt, stop it first so nothing writes there while the role
copies the directory onto the new disk (the next step starts it again):
`ansible -i inventories/lab k8s_bastions -b -m ansible.builtin.shell -a "systemctl stop docker docker.socket containerd"`.

```sh
ansible-playbook -i inventories/lab playbooks/filesystems.yml --limit k8s_bastions 2>&1 | tail -8
ansible-playbook -i inventories/lab playbooks/filesystems.yml --limit k8s_bastions 2>&1 | tail -4   # changed=0
ansible -i inventories/lab k8s_bastions -b -m ansible.builtin.shell -a "findmnt /var/lib/containerd; ls -Zd /var/lib/containerd"
```

### 4. Install, then a second run

```sh
ansible-playbook -i inventories/lab playbooks/k8s_bastion.yml --tags docker 2>&1 | tail -25
ansible-playbook -i inventories/lab playbooks/k8s_bastion.yml 2>&1 | tail -6
```

The first run installs Docker. The full second run must report `changed=0`.

### 5. Check

```sh
ansible -i inventories/lab k8s_bastions -b -m ansible.builtin.shell \
  -a 'rpm -q docker-ce docker-buildx-plugin docker-compose-plugin; systemctl is-active docker; stat -c "%U:%G %a %n" /run/docker.sock; sysctl net.ipv4.ip_forward; getenforce; firewall-cmd --state'
```

Then, as a member of `sg-lab-k8s-users`, log in to mgmt with a new SSH session (the group is read
at login) and pull through Harbor without sudo:

```sh
id | tr ',' '\n' | grep -i k8s-users
docker login registry.lab.local
docker pull registry.lab.local/<project>/<image>:<tag>
docker run --rm registry.lab.local/<project>/<image>:<tag> true && echo container-ok
```

Expect the socket owned by `root:sg-lab-k8s-users` with mode 660, `net.ipv4.ip_forward = 1`,
`Enforcing` and `running`.

**Paste back:** steps 1 and 2 output, step 3's plan, lsblk and findmnt, the recaps, and step 5's output.


---

## 2026-12-04: `vm.max_map_count = 262144` on the app cluster nodes

**Why:** you asked for `vm.max_map_count = 262144` on the application RKE2 nodes. The
`rke2_server` role has a new option, `rke2_sysctl` (`{name: value}`), written to the same
`/etc/sysctl.d/90-rke2.conf` as `net.ipv4.ip_forward` and applied at once, so no reboot is needed.
`ansible/playbooks/group_vars/rke2_app.yml` sets it for `rke2_app` in every environment. The Rancher
cluster (`rke2_rancher`) doesn't get it. Only this task should change: the play runs one node
at a time, and on nodes that have already joined, the join steps report no change.

```sh
cd /srv/tuningfork && git pull
cd ansible
yamllint . && ansible-lint && scripts/check-no-requirement-ids.sh
ansible -i inventories/lab rke2_app -b -m ansible.builtin.command -a 'sysctl -n vm.max_map_count'   # before: 65530
ansible-playbook -i inventories/lab playbooks/rke2_app.yml 2>&1 | grep -E "changed:|PLAY RECAP" -A4
ansible-playbook -i inventories/lab playbooks/rke2_app.yml 2>&1 | tail -6   # changed=0
ansible -i inventories/lab rke2_app -b -m ansible.builtin.shell -a 'sysctl -n vm.max_map_count; cat /etc/sysctl.d/90-rke2.conf'
```

Each node must show `262144`, and the file must hold both lines. The first run must show
`changed` only for "Set the cluster's kernel parameters".

**Paste back:** the lint result, the first run's changed lines and recap, the second recap, and the
last command's output.


---

## 2026-12-04: Gateway API on the app cluster, phase 1: Traefik's Gateway provider and a shared Gateway

**Why:** step 0 showed what RKE2's chart (40.1.013, Traefik 3.7) offers: `providers.kubernetesGateway`
is off, and its `gateway` values create a Gateway in Traefik's namespace with a `web` listener on
8000 and an optional `websecure` listener on 8443, which needs `certificateRefs`. `rancher-config`
now sets, through the same `chart_values` that already holds the `tlsStore`
(`app_cluster_gateway_enabled = true` in the lab unit):

- `providers.kubernetesGateway.enabled: true`. The Ingress and CRD providers stay on, so the
  `crgs` Ingress and the `proxy-backend` ServersTransport keep working.
- the Gateway `kube-system/app-gateway`, listener `websecure`: port 8443 (Traefik's `websecure`, hostPort
  443 behind lb-app), HTTPS, certificate `tls-default-certificate`, routes from every namespace.

Nothing moves to Gateway API yet: no HTTPRoute exists, so traffic is unchanged.

### 1. Check the chart renders these values the way I wrote them

```sh
cd /root/traefik-chart
tar -tzf chart.tgz | grep -i gateway
tar -xzOf chart.tgz --wildcards '*/templates/gateway.yaml' | grep -vE '^\s*$'
sed -n 197,215p values.yaml
```

The values in `terraform/modules/rancher-config/app_cluster.tf` assume three things. In the Gateway
template, `namespacePolicy` is written whole (`toYaml`) under `allowedRoutes.namespaces`, so
`{from: All}` becomes `from: All`. `certificateRefs` is written whole under `tls`. And `gateway.name`
becomes the Gateway's `metadata.name`. **If any of these doesn't hold, or you're not sure, stop here
and paste the output.**

### 2. Plan: only the cluster's chart values change

With the unit's usual `TF_VAR_*` passwords exported (the loop in the unit's header):

```sh
cd /srv/tuningfork && git pull
cd terraform/k8s/lab/rancher-config
terraform fmt -check -recursive /srv/tuningfork/terraform/modules/rancher-config && echo FMT-OK
terragrunt plan -no-color 2>&1 | grep -E '^ *[-+~] |# |Plan:|kubernetesGateway|app-gateway|Error'
```

Expect `~ rancher2_cluster_v2.app[0]` updated in place, with only `chart_values` changing (the new
lines `providers`, `gateway`, `listeners`, `websecure`), and `Plan: 0 to add, 1 to change, 0 to destroy`.
Stop and paste if anything else is in the plan.

### 3. Apply, and wait for Traefik to roll

```sh
terragrunt apply
export KUBECONFIG=~/.kube/lab-app-cluster.yaml
kubectl -n kube-system get helmchartconfig rke2-traefik -o jsonpath='{.spec.valuesContent}{"\n"}'
kubectl -n kube-system get pods | grep helm-install-rke2-traefik
kubectl -n kube-system rollout status ds/rke2-traefik --timeout=10m
kubectl -n kube-system get ds rke2-traefik -o jsonpath='{range .spec.template.spec.containers[0].args[*]}{@}{"\n"}{end}' | grep -i gateway
```

Rancher writes the values into the HelmChartConfig within a minute or two, as it did for the
`tlsStore`. RKE2's helm-install job then upgrades the chart, and the DaemonSet restarts Traefik one
node at a time. If the HelmChartConfig doesn't show `kubernetesGateway` after five minutes, or the
helm-install pod fails, paste `kubectl -n kube-system logs <helm-install pod> | tail -30`.

### 4. Check the Gateway, and that the Ingress still works

```sh
kubectl get gatewayclass
kubectl -n kube-system get gateway
kubectl -n kube-system get gateway app-gateway -o jsonpath='{range .status.conditions[*]}{.type}={.status} {.reason}{"\n"}{end}{range .status.listeners[*]}listener {.name}: {range .conditions[*]}{.type}={.status} {end}{"\n"}{end}'
curl -s -o /dev/null -w '%{http_code}\n' https://crgs.app.lab.local/
for p in $(kubectl -n kube-system get pods -o name | grep 'rke2-traefik-[a-z0-9]*$'); do
  kubectl -n kube-system logs $p --since=10m | grep -E 'ERR|WRN' | tail -3
done
```

The GatewayClass must be `ACCEPTED True`. The Gateway must be `Accepted=True` and `Programmed=True`,
and listener `websecure` `Accepted=True ResolvedRefs=True Programmed=True`. `ResolvedRefs=False`
means Traefik can't read `tls-default-certificate`. The site must answer as before (not 500).

### 5. Second plan

```sh
cd /srv/tuningfork/terraform/k8s/lab/rancher-config
terragrunt plan -no-color 2>&1 | tail -3   # No changes.
```

**Paste back:** each step's output.
