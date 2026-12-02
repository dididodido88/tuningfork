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

## 2026-12-02: join the `app` nodes through Rancher, then finish rancher-config

**Why:** the first real join through `rke2_server` stopped at "Read the registration token". The
role read Rancher's `nodeCommand|expiresAt|tokenSecretName` and split it on `|`. But
`nodeCommand` is `curl ... | sudo sh ...` and has a `|` of its own, so the expiry date was taken
for the secret's name. The command now comes last and the split stops after two fields. If the
token can't be read, the check now shows kubectl's error; until now it was hidden by `no_log`.

### 1. Pull, lint, and the secret's key names (no values shown)

```sh
cd /srv/tuningfork && git pull
cd ansible
yamllint roles/rke2_server && ansible-lint roles/rke2_server
kubectl --kubeconfig ~/.kube/lab-rancher-cluster.yaml -n c-m-xktwz24n get secret crt-token-default-token \
  -o go-template='{{range $k, $v := .data}}{{$k}} {{end}}{{"\n"}}'
```

The role reads the key `token`, so the last command must list it.

### 2. Join, then run again

```sh
ansible-playbook -i inventories/lab playbooks/site.yml --limit 'lb_app:rke2_app' 2>&1 \
  | tee /root/app-join1.log | grep -E '^(fatal|failed)|FAILED|PLAY RECAP' -A6
ls -l ~/.kube/lab-app-cluster.yaml
ansible-playbook -i inventories/lab playbooks/site.yml --limit 'lb_app:rke2_app' 2>&1 | tail -6
```

Each node joins in turn and is Ready before the next. The second run must report `changed=0`.

### 3. The cluster's CA, then rancher-config's second apply

```sh
ansible -i inventories/lab node01.lab.local -b -m ansible.builtin.fetch \
  -a "src=/var/lib/rancher/rke2/server/tls/server-ca.crt dest=/srv/security/certificates/files/lab.local/app/rke2-server-ca.crt flat=true"
```

In `terraform/k8s/lab/rancher-config/terragrunt.hcl`, put back the two lines you set to `null`:

```hcl
app_cluster_ace_ca_file      = "/srv/security/certificates/files/lab.local/app/rke2-server-ca.crt"
app_cluster_certificate_name = "app"
```

Type the secrets at the prompts in the unit's header, then `terragrunt apply`, then
`terragrunt plan`, which must show no changes.

### 4. One more run on the nodes

```sh
cd /srv/tuningfork/ansible
ansible-playbook -i inventories/lab playbooks/site.yml --limit 'lb_app:rke2_app' 2>&1 | tail -6
```

The CIS audit rules pick up the programs RKE2 added. Run until it reports `changed=0`.

**Paste back:** the lint output and key names from step 1, the recaps from steps 2 and 4, and the
end of the apply and plan from step 3.
