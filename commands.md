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

## 2026-12-01: finish the registry, run until `changed=0`

**Why:** the Harbor play passed on a rerun, so the 5-second LDAP timeout on the first AD group
search was a one-off. DNS and LDAPS were both fine. The group search is now retried (3 times, 10
seconds apart) in case it happens again. What's left is the whole `site.yml` on the registry: the
first run may still change a few things, and the second must report `changed=0`.

```sh
cd /srv/tuningfork && git pull
cd ansible
yamllint roles/harbor && ansible-lint roles/harbor
ansible-playbook -i inventories/lab playbooks/site.yml --limit registry.lab.local 2>&1 \
  | tee /root/registry-run1.log | grep -E '^(fatal|failed)|FAILED|PLAY RECAP' -A2
ansible-playbook -i inventories/lab playbooks/site.yml --limit registry.lab.local 2>&1 \
  | tee /root/registry-run2.log | tail -4
```

If the second run reports `changed` above 0, also run
`grep -B3 '^changed:' /root/registry-run2.log | grep TASK`.

**Paste back:** the lint output and both recaps (and the `TASK` lines, if any).

---

## 2026-12-01: rancher-config on the new Rancher (plan hung on the System project)

**Why:** with a fresh state, the plan read Rancher's `System` project before the bootstrap
existed, so the provider had no URL or token yet and the read hung. 903f8c7 makes that read wait
for the bootstrap. For this first apply, before any `app` node has joined, also leave out the two
settings that need a running cluster: the CA file and Traefik's certificate secret.

```sh
cd /srv/tuningfork && git pull
cd terraform/k8s/lab/rancher-config
# In terragrunt.hcl, for this first apply only:
#   app_cluster_ace_ca_file      = null
#   app_cluster_certificate_name = null
# then type the secrets at the prompts in the header of terragrunt.hcl, and:
terragrunt apply
```

Then join the app nodes from `ansible/` (`site.yml --limit 'lb_app:rke2_app'`, until
`changed=0`), fetch the CA, put both settings back, and apply again:

```sh
ansible -i inventories/lab node01.lab.local -b -m ansible.builtin.fetch \
  -a "src=/var/lib/rancher/rke2/server/tls/server-ca.crt dest=/srv/security/certificates/files/lab.local/app/rke2-server-ca.crt flat=true"
```

**Paste back:** the end of each apply (the `Apply complete` line, or the error).
