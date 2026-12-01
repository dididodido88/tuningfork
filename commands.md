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

## 2026-12-01: Harbor's AD group search timed out on the new registry

**Found so far:** Harbor's core log has the cause of the 500:
`LDAP Result Code 200 "Network Error": context deadline exceeded`. That is a timeout: the API call
took 5 seconds, Harbor's default LDAP timeout. Both DCs (`192.168.70.101`, `.102`) answer LDAPS
with certificates that verify, and the bind test passed seconds before. So the question is whether
the timeout repeats, and where the time goes. One common cause is slow DNS inside the Harbor
containers: Harbor (a Go program) looks up `lab.local` through Docker's DNS, which forwards to
the host's name servers. If one of them doesn't answer, or AAAA queries go unanswered, the lookup
alone can use the 5 seconds. Steps 1 and 2 change nothing. Step 3 reruns the Harbor play, whose
tasks are idempotent.

### 1. On the registry, as root: DNS timing on the host and inside harbor-core

Log in to `registry.lab.local`, `sudo -i`, then:

```sh
sed -n '80,95p' /var/log/harbor/core.log
cat /etc/resolv.conf
for i in 1 2 3; do s=$(date +%s%N); getent ahosts lab.local >/dev/null; echo "host rc=$? $(( ($(date +%s%N) - s) / 1000000 )) ms"; done
docker exec harbor-core cat /etc/resolv.conf
docker exec harbor-core sh -c 'command -v getent nslookup; for i in 1 2 3; do s=$(date +%s%N); getent ahosts lab.local >/dev/null; echo "core rc=$? $(( ($(date +%s%N) - s) / 1000000 )) ms"; done'
```

### 2. A and AAAA lookups timed separately (on the registry, as root)

```sh
python3 - <<'PY'
import socket, time
for fam, name in ((socket.AF_INET, "A"), (socket.AF_INET6, "AAAA")):
    t = time.time()
    try:
        r = sorted({a[4][0] for a in socket.getaddrinfo("lab.local", 636, fam, socket.SOCK_STREAM)})
    except Exception as e:
        r = repr(e)
    print(name, round((time.time() - t) * 1000), "ms", r)
PY
command -v dig nslookup
```

If the last command shows `dig`, also run `dig +tries=1 +time=3 @<ns> lab.local AAAA` for each
`nameserver` in `/etc/resolv.conf`, and paste the `status` and `Query time` lines.

### 3. Rerun the Harbor play on maestro, with task timings

```sh
cd /srv/tuningfork/ansible
ANSIBLE_CALLBACKS_ENABLED=ansible.posix.profile_tasks \
  ansible-playbook -i inventories/lab playbooks/harbor.yml --limit registry.lab.local 2>&1 \
  | tee /root/harbor-rerun.log | grep -E 'bind to AD|Find AD group|^fatal|PLAY RECAP' -A2
```

**Paste back:** the output of all three steps. If step 3 passes, the timeout was transient, and the
registry run (site.yml, twice, the second with `changed=0`) follows. If it fails again, steps 1
and 2 show where the 5 seconds go.
