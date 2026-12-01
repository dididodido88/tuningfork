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

## 2026-12-01: sentinel, second run after the CIS and filesystems fixes

**Why:**

- **CIS 6.2.2.2:** the CIS pre-checks now create `/etc/systemd/journald.conf.d`, which fixed the
  first run.
- **`/var/ossec` disk:** the second run then refused `/dev/sde`. The disk itself is a sound GPT:
  `blkid -p`, `fdisk` and `parted` all say `gpt`, and both headers are in place. But udev's stored
  record says `ID_PART_TABLE_TYPE=PMBR`, most likely read while parted was still writing, and the
  role's check read that record through lsblk.
- **Change:** the filesystems role now reads the partition table type from the disk with
  `blkid -p`, not from udev. Nothing else in the check changed.

```sh
cd /srv/tuningfork && git pull
cd ansible
yamllint roles/filesystems roles/cis_safeguards && ansible-lint roles/filesystems roles/cis_safeguards
ansible-playbook -i inventories/lab playbooks/site.yml --limit sentinel.lab.local 2>&1 \
  | tee /root/sentinel-run2.log | grep -E '^(fatal|failed)|FAILED|PLAY RECAP' -A2
```

This run should report `changed=0`. Optionally, correct udev's stale record afterwards (read-only
for the disk: udev only reads it again):

```sh
ansible -i inventories/lab sentinel.lab.local -b -m ansible.builtin.shell \
  -a 'udevadm trigger --action=change /dev/sde && udevadm settle && lsblk -no NAME,PTTYPE /dev/sde'
```

**Paste back:** the recap, any `fatal` lines with their task names, and the `lsblk` line.
