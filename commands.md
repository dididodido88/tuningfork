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

## 2026-12-03: `local-ca-issuer` on its own sub-CA, without name constraints

**Why:** Postgres (`m-pgdb`) rejected Vault's client certificate (`remote error: tls: unknown
certificate`). `local-ca-issuer` signed with `app-cluster-ca`, whose name constraints allow only
`lab.local`, `cluster.local` and `svc`, and the workload's names fall outside them. Constraints are
part of the sub-CA's certificate, so, as you decided, `local-ca-issuer` gets its own sub-CA,
`app-cluster-local-ca`, made **without name constraints or a key-usage limit** (it still signs leaf
certificates only). `internal-ca` keeps `app-cluster-ca` unchanged.

### 1. Make the sub-CA (maestro)

```sh
cd /srv/tuningfork && git pull
cd scripts/certificates/subCA
DOMAIN_NAME=lab.local SUBCA_NAME=app-cluster-local-ca PERMITTED_DNS=none SUBCA_EKU=none ./init-sub-ca.sh
openssl x509 -in /srv/security/certificates/files/lab.local/app-cluster-local-ca/app-cluster-local-ca.crt -noout -text \
  | grep -E 'Subject:|Issuer:|Not After|CA:TRUE|Name Constraints|Extended Key Usage'
curl -sI http://pki.lab.local/crl/app-cluster-local-ca.crl | head -1
```

Type the root key's passphrase at the prompt. The script must end with its OK line saying "no name
constraints; no key-usage limit". The grep must show `CA:TRUE, pathlen:0` and **no** Name
Constraints or Extended Key Usage line. The CRL must answer `200`.

### 2. Plan and apply

The plan must add the secret `local-ca-issuer-ca` and update the ClusterIssuer `local-ca-issuer` in
place (its `secretName` and the two addresses), and change nothing else: `internal-ca` and its
secret must not appear.

```sh
cd /srv/tuningfork/terraform/k8s/lab/app-cluster-pki
terragrunt plan -no-color 2>&1 | grep -E '^ *[-+~]|# |Plan:|No changes'
terragrunt apply
terragrunt plan -no-color 2>&1 | grep -E 'Plan:|No changes'
kubectl --kubeconfig ~/.kube/lab-app-cluster.yaml get clusterissuer internal-ca local-ca-issuer \
  -o custom-columns=NAME:.metadata.name,SECRET:.spec.ca.secretName,READY:.status.conditions[0].status
```

### 3. Reissue the workload's certificates (mgmt, `$NS` set)

cert-manager doesn't re-sign existing certificates when an issuer's CA changes. Deleting a
certificate's secret makes it issue a new one at once:

```sh
kubectl -n "$NS" get certificate -o custom-columns=NAME:.metadata.name,SECRET:.spec.secretName,ISSUER:.spec.issuerRef.name
kubectl -n "$NS" get certificate -o jsonpath='{range .items[?(@.spec.issuerRef.name=="local-ca-issuer")]}{.spec.secretName}{"\n"}{end}' \
  | xargs -r kubectl -n "$NS" delete secret
kubectl -n "$NS" wait certificate --all --for=condition=Ready --timeout=120s
```

Then restart the workload's pods (Vault, `m-pgdb` and anything else mounting those secrets) the
way your deployment does it, for example `kubectl -n "$NS" rollout restart deploy/<name>`.

### 4. Check

```bash
d=$(mktemp -d ~/certchk.XXXX)
for s in $(kubectl -n "$NS" get certificate -o jsonpath='{.items[*].spec.secretName}'); do
  echo "=== $s"
  kubectl -n "$NS" get secret "$s" -o jsonpath='{.data.tls\.crt}' | base64 -d > "$d/tls.crt"
  kubectl -n "$NS" get secret "$s" -o jsonpath='{.data.ca\.crt}'  | base64 -d > "$d/ca.crt"
  openssl x509 -in "$d/tls.crt" -noout -subject -issuer -ext subjectAltName,extendedKeyUsage
  openssl verify -CAfile "$d/ca.crt" -untrusted "$d/tls.crt" "$d/tls.crt"
done
rm -rf "$d"
kubectl -n "$NS" logs deploy/m-vault --tail=20
```

Every certificate must say `OK` with issuer CN `app-cluster-local-ca ...`, and Vault must start
without the TLS error.

**Paste back:** the script's last lines and the grep (step 1), both plans and the issuers (step 2),
and steps 3 and 4.
