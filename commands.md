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

## 2026-11-30: new sentinel VM, CIS 6.2.2.2 "journald.conf.d does not exist"

**Why:** RHEL9-CIS creates `/etc/systemd/journald.conf.d` only when 6.2.1.3 or 6.2.1.4 is on. Both
are off on `siem_servers`, but 6.2.2.x writes into that folder. The CIS pre-checks
(`roles/cis_safeguards`) now create it, 0750, the mode `linux_common` also uses. Other hosts are
unaffected: the folder is already there with that mode.

```sh
cd /srv/tuningfork && git pull
cd ansible
yamllint roles/cis_safeguards && ansible-lint roles/cis_safeguards
ansible-playbook -i inventories/lab playbooks/site.yml --limit sentinel.lab.local 2>&1 \
  | tee /root/sentinel-run1.log | grep -E '^(fatal|failed)|FAILED|PLAY RECAP' -A2
```

If it completes, run it again: the recap should show `changed=0` (auditd's `-e 2` may need the
reboot first; say so if it reports changes).

```sh
ansible-playbook -i inventories/lab playbooks/site.yml --limit sentinel.lab.local 2>&1 | tail -4
```

**Paste back:** both recaps, and any `fatal` lines with their task names.

---

## 2026-12-01: sentinel /var/ossec disk reported as `PMBR`, not `gpt`

**Why:** the filesystems check refused `/dev/sde` (`/var/ossec`) only because lsblk gave its
partition table as `PMBR` instead of `gpt`. The partition name, filesystem and mount point all
match, so it is this role's disk and nothing is touched. `wipefs` (which forces GPT probing) still
finds both GPT headers, so normal probing found the protective MBR but didn't accept the GPT behind
it. These read-only checks compare it with a disk that passed (`/dev/sdb`), to find out why before
I change the check.

```sh
cd /srv/tuningfork/ansible
ansible -i inventories/lab sentinel.lab.local -b -m ansible.builtin.shell -a '
for d in /dev/sde /dev/sdb; do
  echo "===== $d"
  blkid -p -o export "$d"; echo "blkid rc=$?"
  wipefs -n "$d"
  fdisk -l "$d" 2>&1 | grep -viE "^$|^Units|^Sector size|^I/O size"
  parted -s "$d" unit s print 2>&1
  udevadm info -q property -n "$d" | grep -E "ID_PART_TABLE|ID_FS_TYPE"
  echo "MBR partition entries:"; dd if="$d" bs=1 skip=446 count=66 2>/dev/null | od -A d -t x1
done
uptime; last -x reboot | head -3'
```

**Paste back:** the whole output, and answer two questions:

- Did the run before this one complete (its recap), or is this the first run after the pull?
- Was `sentinel` rebooted between the two runs?
