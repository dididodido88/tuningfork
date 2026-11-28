# Renewing cert-manager's sub-CA

How to replace the application cluster's signing CA (the sub-CA behind the ClusterIssuer
`internal-ca`) before it expires, and how to reissue the certificates cert-manager signed with the
old one. Everything runs on maestro, as root, from `/srv/tuningfork`. The examples are for lab
(`lab.local`, `~/.kube/lab-app-cluster.yaml`); for CRGS00/01/02, change the domain, the
kubeconfig and the unit path.

Background: [scripts/certificates/README.md](../../scripts/certificates/README.md) (the sub-CA)
and [the app-cluster-config module](../../terraform/modules/app-cluster-config/README.md)
("Certificates and trust").

## How the swap works

- **The Secret's name never changes.** The sub-CA is the Secret `internal-ca-ca` in
  `cert-manager`, created by Terraform (`kubernetes_secret_v1.issuer_ca`). Its name comes from
  `cluster_issuer_name`. `issuer_ca_name` only chooses which folder on maestro its data is read
  from.
- **So a new `issuer_ca_name` updates the Secret in place.** Terraform rewrites `tls.crt` and
  `tls.key`, and the ClusterIssuer, which points at the same Secret, is unchanged. cert-manager
  signs every new certificate with the new sub-CA from then on.
- **Existing certificates are left alone.** cert-manager doesn't reissue a certificate because
  its issuer's CA changed. Each one keeps the old sub-CA in its chain, and it stays valid for
  as long as the old sub-CA does, because clients trust only the root, and the root doesn't
  change (the `internal-ca-bundle` ConfigMap stays the same).
- **Don't change the Secret with kubectl.** Terraform manages it and would put the old sub-CA
  back on the next apply.

## When to renew, and what must be reissued

A certificate stops validating when any CA in its chain expires. Leaf certificates are valid for
7 years and the sub-CA for 10, so:

| Sub-CA renewed | Certificates that must be reissued (Part 2) |
|---|---|
| **On schedule:** within 3 years of the old sub-CA's issue | None. Every certificate the old sub-CA signed expires before it does, and cert-manager renews each one with the new sub-CA when two thirds of its lifetime has passed. Part 2 only retires the old sub-CA sooner. |
| **Late:** less than 7 years before the old sub-CA expires | Every certificate whose expiry is later than the old sub-CA's. Reissue them before the old sub-CA expires, or they fail then. Reissuing everything signed by the old sub-CA is simplest. |
| **After it has expired** | Everything it signed, at once: those certificates fail validation already. |

Lab's first sub-CA, `app-cluster-ca`, was issued on 2026-11-28 and expires on 2036-11-25. The
on-schedule deadline is about 2029-11-25.

Check the sub-CA's expiry:

```sh
# On maestro, the file:
openssl x509 -in /srv/security/certificates/files/lab.local/app-cluster-ca/app-cluster-ca.crt -noout -subject -enddate

# In the cluster, the Secret cert-manager signs with (its first certificate is the sub-CA):
export KUBECONFIG=~/.kube/lab-app-cluster.yaml
kubectl -n cert-manager get secret internal-ca-ca -o jsonpath='{.data.tls\.crt}' | base64 -d \
  | openssl x509 -noout -subject -enddate
```

cert-manager's expiry metrics (`certmanager_certificate_expiration_timestamp_seconds`) cover the
certificates it issues, not the sub-CA in its Secret. Check the sub-CA by hand, as above.

**Rehearse in lab first.** Run Parts 1 and 2 in lab before any CRGS environment, with at least one
test certificate signed by the old sub-CA.

## Part 1: replace the sub-CA in the Secret

1. **Make the new sub-CA on maestro.** Give it a new name: the root's database refuses a second
   certificate with the same subject, and the old folder must stay for rollback. Name it after
   its year of issue:

   ```sh
   cd /srv/tuningfork
   DOMAIN_NAME=lab.local SUBCA_NAME=app-cluster-ca-2029 scripts/certificates/subCA/init-sub-ca.sh
   ```

   The script prompts for the root key's passphrase. It caps the sub-CA at the root's expiry. If
   the root has less than 10 years left, renew the root first (not covered here).

2. **Check it:**

   ```sh
   D=/srv/security/certificates/files/lab.local
   openssl x509 -in $D/app-cluster-ca-2029/app-cluster-ca-2029.crt -noout -subject -issuer -enddate \
     -ext basicConstraints,nameConstraints,extendedKeyUsage
   openssl verify -CAfile $D/ca/ca.cert.pem $D/app-cluster-ca-2029/app-cluster-ca-2029.crt
   ```

   Expect `CA:TRUE, pathlen:0`, the same permitted DNS names as the old sub-CA, serverAuth and
   clientAuth, and `OK`.

3. **Point the unit at it.** In `terraform/k8s/lab/app-cluster-config/terragrunt.hcl`, change:

   ```hcl
   issuer_ca_name = "app-cluster-ca-2029"
   ```

   Commit the change, so the repository matches the cluster.

4. **Plan.** The unit prompts for Grafana's admin password, as on every run:

   ```sh
   read -rsp "grafana_admin_password: " TF_VAR_grafana_admin_password; echo; export TF_VAR_grafana_admin_password
   cd /srv/tuningfork/terraform/k8s/lab/app-cluster-config && terragrunt plan
   ```

   Expect exactly one change: `kubernetes_secret_v1.issuer_ca[0] will be updated in-place`, with
   `data` shown as sensitive. Stop if the plan replaces the Secret (`-/+`) or changes anything
   else, such as the ClusterIssuer.

5. **Apply:** `terragrunt apply`.

6. **Verify.**

   ```sh
   export KUBECONFIG=~/.kube/lab-app-cluster.yaml

   # The Secret now holds the new sub-CA:
   kubectl -n cert-manager get secret internal-ca-ca -o jsonpath='{.data.tls\.crt}' | base64 -d \
     | openssl x509 -noout -subject -enddate

   # The issuer is Ready:
   kubectl get clusterissuer internal-ca

   # A test certificate is signed by the new sub-CA and validates against the root:
   kubectl create namespace ca-renewal-test
   kubectl apply -f - <<'EOF'
   apiVersion: cert-manager.io/v1
   kind: Certificate
   metadata:
     name: renewal-test
     namespace: ca-renewal-test
   spec:
     secretName: renewal-test-tls
     duration: 61320h
     issuerRef:
       kind: ClusterIssuer
       name: internal-ca
     dnsNames:
       - renewal-test.ca-renewal-test.svc
   EOF
   kubectl -n ca-renewal-test wait --for=condition=Ready certificate/renewal-test --timeout=120s
   kubectl -n ca-renewal-test get secret renewal-test-tls -o jsonpath='{.data.tls\.crt}' | base64 -d > ~/renewal-test.pem
   openssl x509 -in ~/renewal-test.pem -noout -issuer -enddate
   openssl verify -CAfile /srv/security/certificates/files/lab.local/ca/ca.cert.pem -untrusted ~/renewal-test.pem ~/renewal-test.pem
   kubectl delete namespace ca-renewal-test; rm -f ~/renewal-test.pem
   ```

   Expect the issuer to be `app-cluster-ca-2029 cert-manager issuing CA`, an expiry 7 years
   away, and `OK`.

7. **Run a second plan.** It must show no changes.

**Rollback:**
1. Set `issuer_ca_name` back to the old name and apply.
2. Certificates already signed by the new sub-CA stay valid, because both sub-CAs chain to the
   same root.

## Part 2: reissue the certificates signed by the old sub-CA

### 1. List the certificates

This lists every Certificate that uses `internal-ca`, with the sub-CA that signed what is in its
Secret now. It includes those that cert-manager created from Ingress annotations. Other issuers
are left out, such as the self-signed one the trust-manager chart uses for its webhook.

```sh
export KUBECONFIG=~/.kube/lab-app-cluster.yaml

internal_ca_certs() {
  kubectl get certificates -A -o jsonpath='{range .items[*]}{.metadata.namespace} {.metadata.name} {.spec.secretName} {.spec.issuerRef.kind}/{.spec.issuerRef.name}{"\n"}{end}' \
    | awk '$4 == "ClusterIssuer/internal-ca"'
}

show_internal_ca_certs() {
  internal_ca_certs | while read -r ns name secret _; do
    pem=$(kubectl -n "$ns" get secret "$secret" -o jsonpath='{.data.tls\.crt}' </dev/null 2>/dev/null | base64 -d)
    if [ -z "$pem" ]; then printf '%-24s %-32s %s\n' "$ns" "$name" "(no secret yet)"; continue; fi
    issuer=$(printf '%s\n' "$pem" | openssl x509 -noout -issuer -nameopt multiline | sed -n 's/^ *commonName *= //p')
    end=$(printf '%s\n' "$pem" | openssl x509 -noout -enddate | cut -d= -f2)
    printf '%-24s %-32s %-44s %s\n' "$ns" "$name" "$issuer" "$end"
  done
}

show_internal_ca_certs
```

Each line shows the namespace, the Certificate, the sub-CA that signed it and its expiry. The
certificates to reissue are those signed by the old sub-CA (`app-cluster-ca cert-manager issuing
CA`). If you renewed late, those with an expiry later than the old sub-CA's are the ones that
must be reissued.

### 2. Reissue them

Reissue one certificate at a time, and check its application after each one. Either method gives
the certificate a new key pair, signed by the new sub-CA.

**Method A: `cmctl renew` (preferred, no gap).**
- cert-manager issues the new certificate and swaps it into the Secret, so the Secret is never
  missing.
- `cmctl` isn't on the mirror or the bastion yet. Download a `cmctl` release that supports
  cert-manager v1.21 to the mirror first, and check its `cmctl renew --help`.

```sh
cmctl renew -n <namespace> <certificate>
kubectl -n <namespace> wait --for=condition=Ready certificate/<certificate> --timeout=120s
```

**Method B: delete the Secret (kubectl only, short gap).**
- cert-manager reissues a certificate whose Secret is missing.
- Until the new Secret exists (normally seconds):
  - running pods keep the files they already have;
  - a pod that starts in the gap waits for the Secret;
  - Traefik serves its default certificate for that host.
- So do it in a quiet period.

```sh
ns=<namespace>; name=<certificate>
secret=$(kubectl -n "$ns" get certificate "$name" -o jsonpath='{.spec.secretName}')
kubectl -n "$ns" delete secret "$secret"
until kubectl -n "$ns" get secret "$secret" >/dev/null 2>&1; do sleep 2; done
kubectl -n "$ns" wait --for=condition=Ready certificate/"$name" --timeout=120s
```

Don't delete the Certificate itself. Its owner, such as a Helm release, an Ingress or a
manifest, may not recreate it.

### 3. Make the applications use the new certificate

cert-manager updates the Secret. Whether a pod notices depends on how it uses the Secret:

| The pod uses the Secret as | It gets the new certificate |
|---|---|
| A volume (no `subPath`) | The kubelet updates the files within a minute or two. The application must reread them: many read them only at start. |
| A `subPath` mount or environment variables | Only after a restart |
| A TLS secret on an Ingress (Traefik) | Traefik watches its Secrets and reloads them by itself |

Restart those that need it:

```sh
kubectl -n <namespace> rollout restart deployment/<name>    # or statefulset/<name>, daemonset/<name>
```

### 4. Verify

1. Run `show_internal_ca_certs` again. No line may show the old sub-CA.
2. Check each application over TLS, for example:

   ```sh
   openssl s_client -connect <host>:443 -servername <host> -CAfile /srv/security/certificates/files/lab.local/ca/ca.cert.pem </dev/null 2>/dev/null \
     | grep -E 'issuer=|Verify return code'
   ```

   Expect the new sub-CA as issuer and `Verify return code: 0 (ok)`.

## Retiring the old sub-CA

Retire the old sub-CA once the list in Part 2 shows nothing signed by it, or once everything it
signed has expired.

1. **Delete its key on maestro:**

   ```sh
   shred -u /srv/security/certificates/files/lab.local/app-cluster-ca/app-cluster-ca.key
   ```

   Keep its `.crt` and `.fullchain.crt` as a record. The root's `index.txt` already records the
   issuance.
2. **The old key is still in Terraform's state backup.** The unit's backup file
   (`terraform.tfstate.backup` under `terraform/state/`) holds the state from before the swap,
   including the old key, until the next apply replaces it. Protect it like the vault until then.

## Not covered: a leaked sub-CA

- This runbook is for routine expiry.
- If the sub-CA's key leaks, replacing it as above stops new certificates being signed with it,
  but it doesn't make clients distrust it:
  - nothing publishes a revocation list;
  - clients trust everything that chains to the root.
- A leaked sub-CA stays usable to an attacker, within its name constraints, until it expires.
  Responding to that needs a revocation plan or a new root, which is outside this runbook.
