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

## 2026-12-02: finish rancher-config, check the app cluster, then app-cluster-config

**Why:** the app nodes joined through the role: three runs, the last with `changed=0`. The second
run's changes were the CIS audit rules picking up RKE2's programs, as expected. The CA is fetched,
and the saved `rancher-config` plan shows only the post-join changes: the CA on the Authorized
Cluster Endpoint, Traefik's chart values and its certificate secret. What's left: apply it, check
the result, then the cluster's post-install unit.

### 1. Apply rancher-config, then a clean plan

Type the secrets at the prompts in the header of `terraform/k8s/lab/rancher-config/terragrunt.hcl`,
then:

```sh
cd /srv/tuningfork/terraform/k8s/lab/rancher-config
terragrunt apply
terragrunt plan -detailed-exitcode -lock=false >/dev/null 2>&1; echo "exit=$?"
```

`exit=0` means no changes. 2 means changes are left; then paste the plan.

### 2. Check the app cluster from maestro

```sh
# Traefik's default certificate on 443 through lb-app: the app certificate from the internal CA
openssl s_client -connect app.lab.local:443 -servername app.lab.local </dev/null 2>/dev/null \
  | openssl x509 -noout -subject -issuer -ext subjectAltName
# The nodes, through the admin kubeconfig the join wrote
kubectl --kubeconfig ~/.kube/lab-app-cluster.yaml get nodes -o wide
```

In Rancher, download the `app` cluster's kubeconfig (Cluster Management, `app`, Download
KubeConfig), copy it to maestro, and check the direct context through lb-app:

```sh
kubectl --kubeconfig <downloaded file> config get-contexts
kubectl --kubeconfig <downloaded file> --context app-fqdn get nodes
```

### 3. app-cluster-config, the sub-CA, then app-cluster-pki (step 6 of the build)

**Update (after the first try):** the plan failed twice over. The sub-CA `app-cluster-ca` was
missing, and the ClusterIssuer and trust Bundle couldn't be planned before cert-manager and
trust-manager (in the same unit) had installed their CRDs. Both now live in the new unit
`app-cluster-pki`, applied after `app-cluster-config`. Pull first. Nothing from the failed try was
applied.

```sh
cd /srv/tuningfork && git pull
# a) The charts, storage and monitoring
cd terraform/k8s/lab/app-cluster-config
read -rsp "grafana_admin_password: " TF_VAR_grafana_admin_password; echo; export TF_VAR_grafana_admin_password
terragrunt init && terragrunt apply
terragrunt plan -detailed-exitcode -lock=false >/dev/null 2>&1; echo "exit=$?"

# b) The sub-CA (asks once for the root key's passphrase; refuses if it exists already)
cd /srv/tuningfork/scripts/certificates/subCA && DOMAIN_NAME=lab.local ./init-sub-ca.sh
ls -l /srv/security/certificates/files/lab.local/app-cluster-ca/

# c) The ClusterIssuer and the trust bundle (nothing to type)
cd /srv/tuningfork/terraform/k8s/lab/app-cluster-pki
terragrunt init && terragrunt apply
terragrunt plan -detailed-exitcode -lock=false >/dev/null 2>&1; echo "exit=$?"
kubectl --kubeconfig ~/.kube/lab-app-cluster.yaml get clusterissuer,bundle
kubectl --kubeconfig ~/.kube/lab-app-cluster.yaml -n default get configmap internal-ca-bundle
```

Each `exit=` must be 0. The ClusterIssuer `internal-ca` must show `READY True`.

### 4. PVC test on both storage classes

```sh
# IMG: a small image with sh (busybox or similar) that is in Harbor; set it before running.
IMG=registry.lab.local/<project>/<image>:<tag>
export KUBECONFIG=~/.kube/lab-app-cluster.yaml
for c in m-shared-pv m-dedicated-pv; do
kubectl apply -f - <<YAML
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: test-$c, namespace: default}
spec: {storageClassName: $c, accessModes: [ReadWriteMany], resources: {requests: {storage: 1Mi}}}
---
apiVersion: v1
kind: Pod
metadata: {name: test-$c, namespace: default}
spec:
  restartPolicy: Never
  containers:
    - name: w
      image: $IMG
      command: [sh, -c, "echo ok > /data/test && cat /data/test"]
      volumeMounts: [{name: d, mountPath: /data}]
  volumes: [{name: d, persistentVolumeClaim: {claimName: test-$c}}]
YAML
done
sleep 30; kubectl get pvc,pod -n default
kubectl logs -n default test-m-shared-pv; kubectl logs -n default test-m-dedicated-pv
kubectl delete pod,pvc -n default test-m-shared-pv test-m-dedicated-pv
unset KUBECONFIG
```

Say which image you used.

**Paste back:** `exit=` from steps 1 and 3, the output of step 2, the `get` output from step 3, and the `get pvc,pod` and logs
from step 4.
