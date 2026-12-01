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

## 2026-12-01: registry resolves its own name to 127.0.0.1

**Why:** Harbor's pre-check found that `registry.lab.local` resolves to `127.0.0.1` on the
registry itself. Proxmox's cloud-init data turns on `manage_etc_hosts`, and cloud-init's Red Hat
template puts the host's own names on the `127.0.0.1` and `::1` lines of `/etc/hosts`. Every new
VM has this (db and pss too, where nothing checks for it). `linux_common` now has a `hosts` step.
It takes the host's own names off the loopback lines and maps them to the host's address. Other
lines aren't touched, and Proxmox VE hosts are skipped.

### 1. Lint, and the loopback lines before the change

```sh
cd /srv/tuningfork && git pull
cd ansible
yamllint roles/linux_common roles/harbor && ansible-lint roles/linux_common roles/harbor
ansible -i inventories/lab rocky9 -b -m ansible.builtin.shell -a 'grep -nE "^(127[.]|::1)" /etc/hosts'
```

### 2. Preview, then apply, on every Rocky host

```sh
ansible-playbook -i inventories/lab playbooks/linux_common.yml --tags hosts --check --diff 2>&1 \
  | tee /root/hosts-check.log | grep -E '^[-+][^-+]|PLAY RECAP' -A12
ansible-playbook -i inventories/lab playbooks/linux_common.yml --tags hosts 2>&1 | tail -20
ansible -i inventories/lab rocky9 -b -m ansible.builtin.shell \
  -a 'getent ahostsv4 $(hostname -s) | head -1; grep -nE "^(127[.]|::1)" /etc/hosts'
```

Each host should resolve its short name to its own `192.168.70.x` address. Its names should be
gone from the `127.0.0.1` and `::1` lines, and the `localhost` lines should be kept.

### 3. Finish the registry, then run it again

```sh
ansible-playbook -i inventories/lab playbooks/site.yml --limit registry.lab.local 2>&1 \
  | tee /root/registry-run1.log | grep -E '^(fatal|failed)|FAILED|PLAY RECAP' -A2
ansible-playbook -i inventories/lab playbooks/site.yml --limit registry.lab.local 2>&1 | tail -4
```

The second run must report `changed=0`.

**Paste back:** the lint output, the loopback lines from step 1, the diff and the two outputs from
step 2, and both recaps from step 3.
