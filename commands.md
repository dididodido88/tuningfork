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

## 2026-12-01: Harbor's AD group search returns 500 on the new registry

**Why:** the `/etc/hosts` fix worked, and the registry run then reached Harbor's API set-up. The
AD bind test (`/ldap/ping`) passed, so the bind account, its password and LDAPS to at least one DC
work. The next call, the group search for `sg-all-users`, came back `500 internal server error`.
Harbor's API hides the cause; it is in Harbor's core log. The group search uses the stored
configuration, not the ping's request body, and `ldaps://lab.local:636` can reach any DC. So step 2
checks LDAPS on each DC separately. Nothing here changes anything.

### 1. Harbor's own error for that request

```sh
cd /srv/tuningfork/ansible
ansible -i inventories/lab registry.lab.local -b -m ansible.builtin.shell -a \
  'ls -l /var/log/harbor/; grep -n 69c06b96-08e9-4b7b-8965-6fc7815d6c8e /var/log/harbor/core.log;
   grep -inE "ldap" /var/log/harbor/core.log | tail -25'
```

### 2. LDAPS on each DC, from the registry

```sh
ansible -i inventories/lab registry.lab.local -b -m ansible.builtin.shell -a \
  'for ip in $(getent ahostsv4 lab.local | cut -d" " -f1 | sort -u); do echo "== $ip";
     openssl s_client -connect $ip:636 -servername lab.local -verify_hostname lab.local \
       -CAfile /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem </dev/null 2>&1 |
       grep -E "subject=|issuer=|Verify return code|verify error"; done'
```

**Paste back:** both outputs. Then I fix the cause, and the registry run (site.yml, twice, the
second with `changed=0`) follows in the next set.
