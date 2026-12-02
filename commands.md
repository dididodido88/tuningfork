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

## 2026-12-02: app-cluster-config, "cannot re-use a name that is still in use" (read-only)

**Why:** the apply tries to *install* `csi-driver-nfs` (kube-system) and `kube-prometheus-stack`
(cattle-monitoring-system), and Helm refuses because both releases already exist in the cluster.
So Terraform's state no longer tracks them, while cert-manager and trust-manager are still
tracked. The usual cause is an earlier apply whose install failed or timed out (`wait = true`):
Helm keeps the release, but Terraform doesn't save it. These commands show which it is before
anything is changed. Nothing here needs a password.

### 1. What the state holds

```bash
cd /srv/tuningfork/terraform/k8s/lab/app-cluster-config
terragrunt state list
ls -la --time-style=long-iso /srv/tuningfork/terraform/state/k8s/lab/app-cluster-config/
```

### 2. What Helm has in the cluster

Helm keeps each release revision in a secret labelled `owner=helm`, with its status. This needs
only kubectl, run where `~/.kube/lab-app-cluster.yaml` is (maestro or the bastion):

```bash
export KUBECONFIG=~/.kube/lab-app-cluster.yaml
kubectl get secret -A -l owner=helm -L name,version,status --sort-by=.metadata.creationTimestamp
kubectl -n kube-system get pods -l app.kubernetes.io/instance=csi-driver-nfs -o wide
kubectl -n cattle-monitoring-system get pods
```

### 3. What the plan does with the two releases

`+ create` means the state lost them; `-/+` (replace) means one of today's edits forces a new
install. Type Grafana's admin password at the prompt, as for an apply:

```bash
read -rsp "grafana_admin_password: " TF_VAR_grafana_admin_password; echo; export TF_VAR_grafana_admin_password
terragrunt plan -no-color 2>&1 | grep -E '^ *[-+~]|^ *# |Plan:|forces replacement'
```

**Paste back:** the output of steps 1 to 3, and which settings you changed in the unit or module.
