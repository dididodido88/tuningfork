# Certificate scripts

New to certificates? Start with the [user guide](GUIDE.md): what keys, certificates, requests
and CAs are, and each task step by step. This README is the reference.

These scripts build each environment's internal PKI on maestro, as root, outside Ansible and
Terraform. Everything they write goes under `/srv/security/certificates/files/<DOMAIN_NAME>/`.
The `certificates` role and the Terraform units under `terraform/k8s/` read the results from
there. Set `DOMAIN_NAME` (e.g. `lab.local`) before running any of them: it is the only setting
they need (see "Environments").

| Order | Script | Makes |
|---|---|---|
| 1 | `rootCA/init-root.ca.sh` | The self-signed root CA (20 years): `ca/private/ca.key.pem` (encrypted), `ca/ca.cert.pem`, the CA database (`index.txt`, `serial`), a copy of `openssl.cnf`, and `ca/ca.jks` |
| 2 | `crl/pki-crl.sh gen root` | The root's revocation list, published by maestro at `http://pki.<DOMAIN_NAME>/crl/root.crl` (set up once: "Revocation lists" below). Before any certificate is signed, so the address it carries works from the start |
| 3 | `host/generate_host_key_csr.sh` | A key and a CSR for each entry of `host/<DOMAIN_NAME>/host.list`: `<CN>/<CN>.key`, `csr/<CN>.csr` |
| 4 | `host/sign.sh` | The root signs each entry of `host/<DOMAIN_NAME>/sign.list` with its extension profile and the root's CRL address: `<CN>/<CN>.crt`, `.fullchain.crt`, `.p12` |
| 5 | `subCA/init-sub-ca.sh` | A subordinate CA for cert-manager on a Kubernetes cluster: `<SUBCA_NAME>/<SUBCA_NAME>.key`, `.crt`, `.fullchain.crt`, its revocation database `db/`, and its first revocation list |

## Environments

`DOMAIN_NAME` selects the environment (lab: `lab.local`). Nothing in the scripts names one:
- **Paths** are derived from it: `/srv/security/certificates/files/<DOMAIN_NAME>/`, the CRL
  address `http://pki.<DOMAIN_NAME>/` and `/srv/pki/<DOMAIN_NAME>/`.
- **The root CA's config** is the template `rootCA/openssl.cnf`. `init-root.ca.sh` writes the
  environment's CA folder into the copy (`@CA_DIR@`), so each CA's `openssl.cnf` names only its
  own database. `sign.sh`, `init-sub-ca.sh` and `crl/pki-crl.sh` also pin that folder when they
  sign, so even a wrong copy can't write into another environment's database. `sign.sh` warns
  if it finds one.
- **Host lists** live in one folder per environment: `host/<DOMAIN_NAME>/host.list` and
  `sign.list`. The scripts read them by default; a path given as the first argument wins.
- **C, ST and O of host certificates** are read from the environment's root certificate, which
  the root's policy requires them to match.
- **Everything else** is in `env/<DOMAIN_NAME>.env`, committed (lab: [env/lab.local.env](env/lab.local.env)):
  - the root's subject (`ROOT_COUNTRY`, `ROOT_STATE`, `ROOT_ORG`, optional `ROOT_LOCALITY` and
    `ROOT_OU`, `ROOT_CN`), used only when the root is made;
  - the host CSRs' `CSR_LOCALITY`, `CSR_OU` and `CSR_EMAIL`.

  The file holds only `KEY=value` lines and is read, never executed. An unknown key is refused,
  so a typo can't pass unnoticed. A variable set in the shell wins over the file, e.g.
  `CSR_OU=Operations`.

The values live in a file rather than in variables typed each time, so they stay identical for
the life of the PKI and are reviewed in git. The root's subject is fixed for its 20 years, and
every certificate it signs must match it.

**A new environment** (e.g. a CRGS domain), on its maestro:
1. Commit `env/<domain>.env` with the root's subject, and the host lists `host/<domain>/`.
2. Run the scripts in the order above with `DOMAIN_NAME=<domain>`.
3. Set up its revocation lists ("Revocation lists").

## Folder layout

```
/srv/security/certificates/files/<DOMAIN_NAME>/
├── ca/                      root CA (key in private/, never leaves maestro; crlnumber, crl/root.crl.pem)
├── <host>/                  one folder per host certificate
├── app-cluster-ca/          cert-manager sub-CA of the application cluster (db/: its revocations)
└── app-cluster-local-ca/    lab: unconstrained sub-CA of ClusterIssuer local-ca-issuer
/srv/security/certificates/files/csr/   CSRs waiting to be signed
/srv/pki/<DOMAIN_NAME>/                 served by nginx as http://pki.<DOMAIN_NAME>/ (public files only)
├── crl/root.crl, crl/<sub-CA>.crl      revocation lists (DER)
└── certs/root.crt, certs/<sub-CA>.crt  CA certificates (DER)
```

## The cert-manager sub-CA

cert-manager on the application cluster signs pods' certificates with its own CA, so the root's
key never enters the cluster. If the sub-CA's key leaks, the root revokes it (`crl/pki-crl.sh revoke
root CACompromise <serial>`) and a new one replaces it; the root and every host certificate stay
valid. The revocation reaches only clients that check revocation lists ("Revocation lists" below).

What the sub-CA may sign:
- **leaf certificates only** (`pathlen:0`);
- **only names in its permitted DNS domains** (critical name constraints; default `<DOMAIN_NAME>`,
  `cluster.local`, `svc`, each with its subdomains). A certificate for any other name fails
  validation;
- **only server and client authentication** (extended key usage).

```sh
DOMAIN_NAME=lab.local scripts/certificates/subCA/init-sub-ca.sh      # prompts for the root key's passphrase
```

Settings: `SUBCA_NAME` (default `app-cluster-ca`), `SUBCA_CN`, `SUBCA_DAYS` (default 3650,
10 years, capped at the root's expiry), `PERMITTED_DNS` and `SUBCA_EKU`. The header of the script
lists them all. The subject's C, ST and O are copied from the root, as the root's `policy_strict`
requires.

**A sub-CA without limits.** `PERMITTED_DNS=none` and `SUBCA_EKU=none` drop the name constraints
and the key-usage limit; `pathlen:0` always stays. The lab's `app-cluster-local-ca`, behind the
ClusterIssuer `local-ca-issuer`, is made that way (user decision, 2026-12-03), because a workload
there needs certificates for names outside the permitted domains. If its key leaks, it can sign for
any name and any purpose until the root revokes it.

```sh
DOMAIN_NAME=lab.local SUBCA_NAME=app-cluster-local-ca PERMITTED_DNS=none SUBCA_EKU=none \
  scripts/certificates/subCA/init-sub-ca.sh
```

- **The key is unencrypted**, because cert-manager reads it from a Kubernetes Secret, and the
  Terraform unit that creates that Secret keeps a copy in its local state. Keep both as
  protected as the vault.
- **The script never overwrites anything.** It records the issuance in the root's database and
  uses the same lock as `sign.sh`.
- **Lifetimes:** pods' certificates are 7 years, set by each Certificate's `duration`. A
  certificate must not outlive the CA that signed it, so renew the sub-CA before its last 7
  years begin, that is within 3 years of issue.
- **Renewal:** run the script again with a new `SUBCA_NAME` (e.g. `app-cluster-ca-2029`), then
  point the Terraform unit at it. The root's database refuses a second certificate with the same
  subject, and `SUBCA_CN` defaults to one built from the name. The step-by-step procedure,
  including reissuing the certificates signed by the old sub-CA:
  [ansible/docs/cert-manager-sub-ca-renewal.md](../../ansible/docs/cert-manager-sub-ca-renewal.md).

## Revocation lists

maestro publishes one revocation list (CRL) per CA, over plain HTTP, at `http://pki.<DOMAIN_NAME>/`.
Plain HTTP is the standard for CRLs: each list is signed, and checking an HTTPS certificate's
revocation can't depend on HTTPS. Every certificate carries the address of its issuer's list:
- `sign.sh` and `init-sub-ca.sh` give theirs `http://pki.<DOMAIN_NAME>/crl/root.crl`
  (`CRL_URL`, `CRL_BASE_URL`);
- cert-manager gives every certificate it issues `http://pki.<DOMAIN_NAME>/crl/<sub-CA>.crl`,
  through the ClusterIssuer (`pki_base_url` in `terraform/k8s/<ENV>/app-cluster-pki`).

A certificate without that address can't be revoked in practice: no client knows where to look.

**Who checks.** Only clients that check revocation lists see a revocation:
- **Checks by default:** Windows' own TLS (Schannel and CryptoAPI).
- **Checks only when configured:** OpenSSL and curl on Linux, and Java.
- **Chrome and Edge:** check our private root only with the policy
  `RequireOnlineRevocationChecksForLocalAnchors`. With it on, they also refuse a connection when the
  list can't be fetched. It is off.
- **Never checks:** Go programs, which includes Kubernetes, Rancher, Harbor, Traefik and
  cert-manager.

**Lifetimes (decided 2026-11-28).** A client keeps a list until its next update, so a revocation
reaches it at the latest one lifetime later. Once a list expires, a client that enforces
revocation refuses every certificate of that CA.

| List | Valid | Rebuilt |
|---|---|---|
| `root.crl` | 365 days (`ROOT_CRL_DAYS`) | By hand, once a year, because the root's key needs its passphrase: `DOMAIN_NAME=<domain> scripts/certificates/crl/pki-crl.sh gen root` |
| `<sub-CA>.crl` | 30 days (`SUBCA_CRL_DAYS`) | Daily, by the timer `pki-crl@<domain>.timer` (the sub-CA's key is unencrypted) |

The same timer runs `pki-crl check` each day. The check fails, which shows in
`systemctl --failed`, in these cases:
- the root's list expires within 30 days;
- a sub-CA's list hasn't been rebuilt for a week;
- a list is missing;
- a sub-CA is due for renewal (less than 7 years and 90 days left).

The root's yearly renewal relies on that failure, so look at `systemctl --failed` on maestro.

### Setting up maestro (once per environment)

As root, from `/srv/tuningfork`, with lab's values:

1. **DNS.** Add `pki.lab.local` in AD DNS, as an alias (CNAME) of maestro or an A record. Lab: alias of `maestro.lab.local`.
2. **Publish folder and SELinux label.** SELinux stays enforcing.
   ```sh
   install -d -m 0755 /srv/pki /srv/pki/lab.local /srv/pki/lab.local/crl /srv/pki/lab.local/certs
   semanage fcontext -a -t httpd_sys_content_t '/srv/pki(/.*)?'
   restorecon -Rv /srv/pki
   ```
3. **nginx.**
   - In `/etc/nginx/conf.d/repo.conf`, make the existing servers the default: `listen 80 default_server;` and
     `listen 443 ssl default_server;`. `pki.conf` loads first, so without this, requests by IP
     or by another name would land on it.
   - Install the site, then test and reload:
     ```sh
     cp scripts/certificates/crl/nginx-pki.conf /etc/nginx/conf.d/pki.conf   # elsewhere: sed 's/lab\.local/<domain>/g'
     nginx -t && systemctl reload nginx
     ```
   - The firewall already allows `http`.
4. **Script and timer.**
   - Install them; `/usr/local/sbin` is labelled `bin_t`, so systemd may run the script:
     ```sh
     install -m 0755 scripts/certificates/crl/pki-crl.sh /usr/local/sbin/pki-crl
     install -m 0644 scripts/certificates/crl/pki-crl@.service scripts/certificates/crl/pki-crl@.timer /etc/systemd/system/
     restorecon -v /usr/local/sbin/pki-crl /etc/systemd/system/pki-crl@.*
     systemctl daemon-reload
     systemctl enable --now pki-crl@lab.local.timer
     ```
   - Install the script again after it changes in git.
5. **The root's first list.** Asks for the root key's passphrase:
   ```sh
   DOMAIN_NAME=lab.local scripts/certificates/crl/pki-crl.sh gen root
   curl -sI http://pki.lab.local/crl/root.crl      # 200, Content-Type: application/pkix-crl
   ```

### Revoking a certificate

```sh
# A host certificate or a sub-CA, signed by the root: by serial (index.txt, or openssl x509 -serial)
DOMAIN_NAME=lab.local scripts/certificates/crl/pki-crl.sh revoke root keyCompromise 1A2B

# A certificate cert-manager issued: by file, taken from its Secret
kubectl -n <ns> get secret <name> -o jsonpath='{.data.tls\.crt}' | base64 -d > /root/revoke.pem
DOMAIN_NAME=lab.local scripts/certificates/crl/pki-crl.sh revoke app-cluster-ca keyCompromise /root/revoke.pem
```

The script lists what it will revoke and asks you to type `yes`. It then rebuilds and publishes
that CA's list at once.
- **Reasons:** `keyCompromise` when a key leaked, `superseded` when a certificate is replaced,
  `cessationOfOperation` when a host is retired, `CACompromise` for a sub-CA's leaked key,
  `affiliationChanged` or `unspecified` otherwise.
- **A revocation can't be undone.**

**Replacing a certificate that has the same subject.** The root's database refuses a new
certificate while a valid one with the same subject exists (`unique_subject = yes`). So:
1. revoke the old one first, with reason `superseded`;
2. then sign the new one.

To rebuild all of an environment's host certificates, revoke every valid one listed in
`ca/index.txt` (status `V`). Sub-CA databases allow repeated subjects, because cert-manager
reissues certificates.

## Checking a certificate

```sh
openssl x509 -in <file>.crt -noout -subject -issuer -enddate -ext basicConstraints,nameConstraints,extendedKeyUsage
openssl verify -CAfile /srv/security/certificates/files/<DOMAIN_NAME>/ca/ca.cert.pem <file>.crt

# Its revocation list's address, and a check against that list, fetched over HTTP:
openssl x509 -in <file>.crt -noout -ext crlDistributionPoints
openssl verify -crl_check -crl_download -CAfile /srv/security/certificates/files/<DOMAIN_NAME>/ca/ca.cert.pem <file>.crt

# A published list:
curl -s http://pki.<DOMAIN_NAME>/crl/root.crl | openssl crl -inform DER -noout -text | head -20
```

On Windows, `certutil -verify -urlfetch <file>.crt` fetches the lists the way Windows clients do.
