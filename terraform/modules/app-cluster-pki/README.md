# Module `app-cluster-pki`

The application cluster's PKI objects: cert-manager's ClusterIssuer, backed by the cluster's own
sub-CA, and trust-manager's Bundle, which puts the internal root CA into every namespace. Step 6
of an environment build ([README.md](../../../README.md), "Building a new environment, in
order"), applied by hand with `terraform/k8s/<ENV>/app-cluster-pki` **after**
`app-cluster-config`, which installs cert-manager, trust-manager and their CRDs.

**Why a unit of its own:** the ClusterIssuer and the Bundle are custom resources. Terraform's
`kubernetes_manifest` checks their CRDs while it plans. In the same unit as the charts, a new
cluster could not be planned at all: the CRDs only exist once the charts are installed. In this
unit they are always installed already (Terragrunt `dependencies` on `../app-cluster-config`).

It reaches the cluster directly, through the RKE2 admin kubeconfig the Ansible play `rke2_app.yml`
copies to the control node (`~/.kube/<ENV>-app-cluster.yaml`). Nothing is typed at a prompt.

**Before the first apply:** the sub-CA, made on maestro by
`scripts/certificates/subCA/init-sub-ca.sh` (`DOMAIN_NAME=<domain>`, default `SUBCA_NAME`
`app-cluster-ca`). Without it, the plan stops with a message that says so.

## What it creates

| Resource | What it is |
|---|---|
| `kubernetes_secret_v1.issuer_ca` | The cluster's sub-CA (`<issuer_ca_name>`: sub-CA + root, and its key) as `internal-ca-ca` in `cert-manager` |
| `kubernetes_manifest.cluster_issuer` | ClusterIssuer `internal-ca`, type CA, signing with that sub-CA; with `pki_base_url`, it writes the sub-CA's revocation list and certificate addresses into every certificate |
| `kubernetes_secret_v1.extra_issuer_ca` | Per entry of `extra_cluster_issuers` (issuer name => sub-CA), that sub-CA as `<name>-ca` in `cert-manager`. Lab: `local-ca-issuer-ca` from `app-cluster-local-ca`, a sub-CA without name constraints or key-usage limits |
| `kubernetes_manifest.cluster_issuer_alias` | Per entry, ClusterIssuer `<name>`, type CA, signing with its own secret and naming its own sub-CA's revocation list and certificate address. For workloads that expect a given issuer name |
| `kubernetes_cluster_role_v1.issuer_referencer` | Per entry, the ClusterRole `cert-manager-referencer:<name>`: verb `reference` on the `cert-manager.io` signer `<name>` only. Nothing is bound to it; the workload binds its own ServiceAccount |
| `kubernetes_config_map_v1.root_ca` | The internal root CA (public certificate), the bundle's source, in `cert-manager` |
| `kubernetes_manifest.trust_bundle` | trust-manager Bundle `internal-ca-bundle`: the root CA as ConfigMap `internal-ca-bundle` (key `ca.crt`) in every namespace |

The main issuer is left out while `issuer_ca_name` is null, the bundle while
`trust_bundle_enabled` is false. The extra issuers don't depend on either.

## Certificates and trust

Decided by the user (2026-11-28). The design follows best practice for an air-gapped
internal PKI:
- **The root's key never enters the cluster.** cert-manager signs with the cluster's own
  **subordinate CA**, made on maestro by `scripts/certificates/subCA/init-sub-ca.sh`
  ([README](../../../scripts/certificates/README.md)).
  - It can sign only leaf certificates (`pathlen:0`).
  - It can sign only for the environment's domain, `cluster.local` and `svc` (name constraints).
  - It can sign only server and client certificates.
  - If it leaks, the root revokes it and a new one replaces it
    ([the renewal runbook](../../../ansible/docs/cert-manager-sub-ca-renewal.md), "A leaked sub-CA").
- **One ClusterIssuer, `internal-ca`, of type CA.** It is cert-manager's built-in issuer, so there
  is no ACME, Vault or AD CS service to run.
- **trust-manager distributes only the public root.** It is the ConfigMap `internal-ca-bundle`,
  key `ca.crt`, in every namespace, new ones included. It holds no intermediates, because servers
  send theirs in their chain, and no public CAs.
- **Expiry is watched.** cert-manager's ServiceMonitor feeds the cluster's Prometheus
  (`certmanager_certificate_expiration_timestamp_seconds`).
- **Certificates can be revoked.** With `pki_base_url` (lab: `http://pki.lab.local`), each certificate
  names the sub-CA's revocation list (`<pki_base_url>/crl/<issuer_ca_name>.crl`) and the sub-CA's
  certificate (`/certs/<issuer_ca_name>.crt`), served by maestro and rebuilt daily
  ([scripts/certificates/README.md](../../../scripts/certificates/README.md), "Revocation lists").
  Only clients that check revocation lists see a revocation; Go programs don't.

**Certificates are valid for 7 years** (`certificate_duration`, `61320h`). cert-manager v1.21.3
has no cluster-wide default lifetime (no controller flag), and without one a certificate gets
cert-manager's 90 days. So every request sets it.

A Certificate:

```yaml
apiVersion: cert-manager.io/v1
kind: Certificate
metadata:
  name: my-app
  namespace: my-app
spec:
  secretName: my-app-tls
  duration: 61320h          # 7 years: always set it
  issuerRef:
    kind: ClusterIssuer
    name: internal-ca
  dnsNames:
    - my-app.lab.local
    - my-app.my-app.svc
    - my-app.my-app.svc.cluster.local
```

An Ingress, through cert-manager's ingress annotations:

```yaml
metadata:
  annotations:
    cert-manager.io/cluster-issuer: internal-ca
    cert-manager.io/duration: 61320h
```

To trust the internal CA, a pod mounts the ConfigMap `internal-ca-bundle` (key `ca.crt`) and
points its TLS client at it, for example `SSL_CERT_FILE=/etc/internal-ca/ca.crt`.

**Names outside the sub-CA's constraints:**
- cert-manager still issues the certificate, but clients reject it.
- Ask only for names under the environment's domain, `cluster.local` or `svc`.

**Renewal:**
- **Pod certificates:** cert-manager renews them itself, by default when two thirds of their
  lifetime has passed.
- **The sub-CA:** renew it within 3 years of issue, so it outlives every 7-year leaf.
  1. Run the script with a new `SUBCA_NAME`.
  2. Set `issuer_ca_name` to it.
  3. Apply. Terraform updates the Secret `internal-ca-ca` in place, cert-manager signs new
     certificates with the new sub-CA, and pods keep trusting the same root.
  4. Existing certificates keep the old sub-CA until they are reissued.

  The full procedure, including how to reissue those certificates, is in
  [ansible/docs/cert-manager-sub-ca-renewal.md](../../../ansible/docs/cert-manager-sub-ca-renewal.md).

**Secrets in the state:** the sub-CA's key is in the Secret and in this unit's local state, like
Traefik's key in rancher-config. Keep `terraform/state/` as protected as the vault.

## Outputs

`cluster_issuer`, `extra_cluster_issuers` (each one's sub-CA and ClusterRole), `issuer_crl_url`, `trust_bundle`
(name and key) and `certificate_duration`.
