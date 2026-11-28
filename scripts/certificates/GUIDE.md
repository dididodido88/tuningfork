# Certificates: a user guide

This guide explains how the environment's certificates work, and how to use the scripts in this
folder to issue, replace, revoke and check them. It assumes no knowledge of certificates. If you
already know X.509, the [README](README.md) is the shorter reference.

Contents:
1. [Why we need certificates](#1-why-we-need-certificates)
2. [The ideas, in plain language](#2-the-ideas-in-plain-language)
3. [Our setup at a glance](#3-our-setup-at-a-glance)
4. [Rules that keep it safe](#4-rules-that-keep-it-safe)
5. [Before you run anything](#5-before-you-run-anything)
6. [Tasks, step by step](#6-tasks-step-by-step)
7. [Reading a certificate](#7-reading-a-certificate)
8. [When something goes wrong](#8-when-something-goes-wrong)
9. [Glossary](#9-glossary)

---

## 1. Why we need certificates

When your browser or a program connects to `https://registry.lab.local`, two questions must be
answered before any data is sent:

- **Is this really the registry,** and not another machine pretending to be it?
- **Can the conversation be private,** so nobody on the network can read or change it?

TLS, the "S" in HTTPS, answers both. To do that, every server needs a **certificate**: a small
file that says "this is `registry.lab.local`", which someone the client trusts has vouched for.

On the internet, public companies vouch for websites. Our environments are air-gapped and use
internal names like `lab.local`, so we run our own: a **private certificate authority** on
maestro. The scripts in this folder are that authority's tools.

## 2. The ideas, in plain language

### Key pairs: a private key and a public key

Everything starts with a **key pair**: two large numbers, made together, that belong together.

- **The private key** is the secret. Whoever holds it can prove they own the pair. It never
  leaves the machine it belongs to. Files: `<name>.key`, and the root's `private/ca.key.pem`.
- **The public key** can be shown to anyone. It can check proofs made with the private key, but
  it can't make them.

A good picture is a wax seal: only the owner has the seal (private key), but anyone with a
picture of the seal's pattern (public key) can check whether a letter was sealed by it.

Whatever is made with the private key, a **signature**, can be checked with the public key. A
signature can't be forged without the private key. That is why a leaked private key is the one
thing that really matters: whoever has it can pretend to be its owner.

### Certificates: an ID card for a public key

A public key on its own is just a number. It doesn't say whose it is. A **certificate** binds a
public key to a name, like an ID card binds a photo to a person. It holds:

| Part | What it is | Example |
|---|---|---|
| Subject | Who the certificate is for | `CN=registry.lab.local, O=Lab Org, ...` |
| Subject Alternative Names (SAN) | Every name and address the certificate is valid for. **Clients check this, not the subject.** | `DNS:registry.lab.local, DNS:registry` |
| Public key | The owner's public key | (RSA, 4096 bits) |
| Validity | From when, until when | `Nov 28 2026` to `Feb 21 2047` |
| Issuer | Who vouched for it | `CN=Lab Root CA` |
| Extensions | Rules: what the certificate may be used for, and where to check whether it was revoked | `serverAuth`, CRL address |
| Signature | The issuer's signature over all of the above | |

A certificate is public. It contains no secret and can be copied freely. Only its private key is
secret.

### Certificate authorities, and why clients trust them

A **certificate authority (CA)** is whoever signs certificates. A client trusts a certificate
when:

1. it was signed by a CA the client already trusts;
2. it hasn't expired;
3. it names the server the client asked for (in the SAN);
4. it hasn't been revoked, for clients that check.

The client's list of CAs it trusts is its **trust store**. Ours contains our **root CA**. The
`certificates` Ansible role puts the root's certificate on every Linux host. Windows machines
need it in their trust store too, for example through a Group Policy in AD. The root's
certificate is public, so handing it out is safe.

### The hierarchy: root, intermediate, leaf

CAs form a tree, called the hierarchy or chain:

- **The root CA** is at the top. It signs its own certificate: nobody vouches for it. It is
  trusted only because we put it in every trust store. Its key is the most valuable thing in the
  environment.
- **An intermediate CA, or sub-CA,** is a CA whose certificate the root signed. It can sign
  certificates itself. That keeps the root's key out of places that need to issue certificates
  often.
- **A leaf certificate** is an end certificate for a server, client or pod. It can't sign
  anything.

A client checks a leaf by following the signatures up to a root it trusts: leaf → sub-CA → root.
The server sends its certificate and any intermediates, called the **full chain**, so that the
client can follow that path.

### The request and signing process

A certificate is made in three steps. The private key never travels.

```
 1. Make a key pair          2. Ask for a certificate            3. The CA signs it
 ┌──────────────────┐        ┌───────────────────────┐          ┌──────────────────────┐
 │ private key      │        │ CSR: public key +     │          │ CA checks the CSR,   │
 │ (stays here,     │──────► │ names, signed with    │────────► │ adds rules and dates │
 │  secret)         │        │ the private key       │          │ and signs it         │
 └──────────────────┘        └───────────────────────┘          └──────────┬───────────┘
                                                                           │
                                       4. The certificate goes back next   ▼
                                          to the private key       certificate (public)
```

- **The CSR (certificate signing request)** says "please certify this public key for these
  names". It is signed with the private key, which proves the requester holds it. A CSR contains
  no secret.
- **The CA** checks the request against its policy, adds the rules and the validity dates, signs
  it, and records it in its database. The result is the certificate.

In our scripts, `generate_host_key_csr.sh` is steps 1 and 2, and `sign.sh` is step 3.

### Expiry, renewal and revocation

- **Expiry.** Every certificate has an end date. After it, clients refuse it. Renewal means
  issuing a new certificate before then.
- **Revocation** cancels a certificate before its end date, because its key leaked or the host
  was retired. A CA publishes a **revocation list (CRL)**: a signed list of the serial numbers it
  has cancelled. Each certificate carries the address of its CA's list, and clients that check
  download it.

  Not every client checks. Windows does by default. Most Linux tools and every Go program,
  which includes Kubernetes, Rancher and Harbor, don't. So revocation is a safety net, not a
  guarantee, and protecting private keys stays the first defence.

### File types you will see

| File | Contains | Secret? |
|---|---|---|
| `<name>.key` | A private key | **Yes** |
| `<name>.csr` | A certificate request | No |
| `<name>.crt`, `ca.cert.pem` | A certificate | No |
| `<name>.fullchain.crt` | The certificate followed by the CA's certificate (the chain a server sends) | No |
| `<name>.p12` | PKCS#12: private key and certificates in one file, for programs that want that. Password `changeit` by default. | **Yes**: it holds the key |
| `ca.jks` | Java keystore holding only the root's certificate, for Java programs' trust | No |
| `<name>.crl` | A revocation list | No |

Most of these are **PEM** files: text starting with a line like `-----BEGIN CERTIFICATE-----`.
The revocation lists that maestro serves are **DER**, the same data in binary form.

## 3. Our setup at a glance

```
                          Lab Root CA
              (maestro; key encrypted; valid 20 years)
               │                                  │
               │ signs                            │ signs
               ▼                                  ▼
     host certificates                     app-cluster-ca  (sub-CA, 10 years)
     dc1, maestro, pve1, registry, ...     its key lives in the application cluster
     (20 years by default)                        │
                                                  │ cert-manager signs
                                                  ▼
                                      pods' certificates (7 years)
```

| Item | Where | Valid | Made by |
|---|---|---|---|
| Root CA | maestro: `/srv/security/certificates/files/<domain>/ca/` | 20 years | `rootCA/init-root.ca.sh`, once per environment |
| Host certificates | maestro: `/srv/security/certificates/files/<domain>/<host>/`, copied to each host by the `certificates` role | 20 years (`CERT_DAYS` changes it) | `host/generate_host_key_csr.sh`, then `host/sign.sh` |
| cert-manager's sub-CA | maestro: `.../<domain>/app-cluster-ca/`, and a Secret in the cluster | 10 years | `subCA/init-sub-ca.sh` |
| Pods' certificates | The cluster, made on request by cert-manager | 7 years | cert-manager |
| Revocation lists | `http://pki.<domain>/crl/`, served by maestro | 1 year (root), 30 days (sub-CA) | `crl/pki-crl.sh` |

Each environment (lab, CRGS00, CRGS01, CRGS02) has its own separate root. `DOMAIN_NAME` (lab:
`lab.local`) tells the scripts which one you are working on.

**Why the sub-CA:** cert-manager issues certificates to pods automatically, so it needs a CA key
inside the cluster. Giving it the root's key would put the most valuable key in the busiest
place. The sub-CA limits the damage:
- it can sign only leaf certificates;
- it can sign only for our own names (`<domain>`, `cluster.local`, `svc`);
- it can sign only server and client certificates;
- if it leaks, the root revokes it and a new one replaces it.

## 4. Rules that keep it safe

1. **Private keys stay where they are.**
   - The root's key never leaves maestro.
   - A host's key goes only to that host, through the `certificates` role.
   - Never email, chat, copy to a laptop or commit a `.key` or `.p12` file.
2. **The root's passphrase is typed at the prompt.** Don't write it into a file or a script.
3. **Never edit the CA's files by hand:** `index.txt`, `serial`, `crlnumber`, `openssl.cnf`. They
   are the CA's record of everything it has signed and revoked.
4. **The scripts never overwrite** a key or certificate. If one exists, they skip it and say so.
   To replace a certificate, follow "Replace a host's certificate" below.
5. **Work as root on maestro,** from the repository checkout `/srv/tuningfork`.
6. **Revocation can't be undone.** Check the serial number twice.

## 5. Before you run anything

```sh
sudo -i                        # the CA's files are root's
cd /srv/tuningfork && git pull
export DOMAIN_NAME=lab.local   # the environment you are working on
```

- **Passphrase:** `sign.sh` and some `pki-crl.sh` commands ask once for the root key's
  passphrase. Typing it wrong is harmless: the script stops.
- **Per-environment settings** are in `env/<DOMAIN_NAME>.env`:
  - the root's subject;
  - the locality (L) and organizational unit (OU) that host requests carry.

  The country (C), province (ST) and organization (O) are copied from the root certificate,
  because the root signs only requests that match it.
- **Host lists** are in `host/<DOMAIN_NAME>/host.list` and `host/<DOMAIN_NAME>/sign.list`.

## 6. Tasks, step by step

In the commands below:
- `D` is `/srv/security/certificates/files/$DOMAIN_NAME`;
- `S` is `scripts/certificates`.

```sh
D=/srv/security/certificates/files/$DOMAIN_NAME
S=scripts/certificates
```

### Issue a certificate for a new host

Example: a new server `app5.lab.local` at 192.168.70.55, which serves HTTPS.

1. **Add the host to `host/lab.local/host.list`,** one line, four fields separated by `|`:

   ```
   app5|app5.lab.local|DNS:app5.lab.local,DNS:app5,IP:192.168.70.55|serverAuth
   ```

   | Field | Meaning |
   |---|---|
   | `app5` | The short name. It names the folder and files, and must be the host's short name in the Ansible inventory, because that is where the `certificates` role looks. |
   | `app5.lab.local` | The full name, written into the subject |
   | `DNS:...,IP:...` | Every name and address clients will use to reach it (the SAN). A client refuses a name missing from this list. |
   | `serverAuth` | What it is for. `sign.list`'s profile decides in the end. |

2. **Add it to `host/lab.local/sign.list`,** with a signing profile:

   ```
   app5|server_cert
   ```

   | Profile | For |
   |---|---|
   | `server_cert` | A server: HTTPS, LDAPS and so on. The usual choice. |
   | `server_client_cert` | A machine that is a server and also logs in to others with its certificate (the domain controllers) |
   | `client_cert` | A client that authenticates with a certificate only |
   | `idrac_cert` | A Dell iDRAC |

3. **Make the key and the request (CSR):**

   ```sh
   $S/host/generate_host_key_csr.sh
   ```

   It processes every line of the list:
   - New hosts get a key, in `$D/app5/app5.key`.
   - Hosts that already have a key keep it.
   - Every host gets a fresh request in `/srv/security/certificates/files/csr/`. Rewriting
     requests is harmless.

4. **Sign it with the root.** This asks for the passphrase:

   ```sh
   $S/host/sign.sh
   ```

   - Hosts that already have a certificate are reported in red as `Certificate already exists,
     NOT overwriting` and skipped. That is expected: only the new host is signed.
   - The new host gets `app5.crt`, `app5.fullchain.crt` and `app5.p12` in `$D/app5/`.

5. **Check it** (section 7):

   ```sh
   openssl x509 -in $D/app5/app5.crt -noout -subject -ext subjectAltName -enddate
   ```

6. **Install it on the host** with Ansible:

   ```sh
   cd /srv/tuningfork/ansible
   ansible-playbook -i inventories/lab playbooks/certificates.yml --limit app5
   ```

   Add your usual vault option if Ansible asks for one. The role checks the files first, then
   copies them to `/etc/pki/tls/`. Restart the service that uses the certificate so it loads the
   new one.

7. **Commit** the list changes, so the repository knows the host.

### Replace a host's certificate

You need this when a host's names or addresses change, when its key may have leaked, or when it
nears expiry.

The root refuses to sign a second valid certificate with the same subject. So the old one is
revoked first. Do the whole procedure in one sitting: between the revoke and the install,
clients that check revocation refuse the host.

1. **Find the old certificate's serial number:**

   ```sh
   openssl x509 -in $D/app5/app5.crt -noout -serial -subject -enddate
   ```

2. **Revoke it.** This asks for the passphrase and asks you to type `yes`:

   ```sh
   $S/crl/pki-crl.sh revoke root superseded <serial>
   ```

   Use `keyCompromise` instead of `superseded` if the key may have leaked.

3. **Move the old files aside,** so a new key is made:

   ```sh
   mkdir -p -m 700 /root/retired-certs
   mv $D/app5 /root/retired-certs/app5-$(date +%F)
   ```

4. **Update the list if needed,** for new names or addresses. Then make the new key and
   request, sign them, check them and install them: steps 3 to 6 of "Issue a certificate".
   To do only this host, give the scripts a one-line list:

   ```sh
   grep '^app5|' $S/host/lab.local/host.list > /root/one.host.list
   grep '^app5|' $S/host/lab.local/sign.list > /root/one.sign.list
   $S/host/generate_host_key_csr.sh /root/one.host.list
   $S/host/sign.sh /root/one.sign.list
   ```

5. **Delete the old key** once the new certificate works:

   ```sh
   shred -u /root/retired-certs/app5-*/app5.key /root/retired-certs/app5-*/app5.p12
   ```

### Revoke a certificate

You need this when a key leaked or a host is retired.

```sh
openssl x509 -in $D/<host>/<host>.crt -noout -serial                     # find the serial
$S/crl/pki-crl.sh revoke root keyCompromise <serial>                     # a leaked key
$S/crl/pki-crl.sh revoke root cessationOfOperation <serial>              # a retired host
```

The script shows what it will revoke and asks you to type `yes`. It then publishes the updated
list at `http://pki.<domain>/crl/root.crl` straight away.
- **Reasons:** `keyCompromise`, `superseded`, `cessationOfOperation`, `affiliationChanged`,
  `CACompromise` (a sub-CA's key) and `unspecified`.
- **Clients may lag:** a client that already downloaded the list may not see the revocation
  until it fetches the list again, up to its next-update date.

For a certificate that cert-manager issued, see the README, "Revoking a certificate".

### Renew the root's revocation list (once a year)

The root's list is valid for one year and must be re-signed before it expires. When it expires,
Windows clients refuse every certificate in the environment.

- **How you'll know:** maestro's daily check fails 30 days before expiry. It shows in
  `systemctl --failed` and in `journalctl -u pki-crl@lab.local`.
- **To renew:**

  ```sh
  $S/crl/pki-crl.sh gen root      # asks for the passphrase
  $S/crl/pki-crl.sh check
  ```

The sub-CA's list renews itself every day: its key needs no passphrase.

### Renew or replace cert-manager's sub-CA

Follow the runbook, [ansible/docs/cert-manager-sub-ca-renewal.md](../../ansible/docs/cert-manager-sub-ca-renewal.md).
It is due within 3 years of the sub-CA's issue, and maestro's daily check reminds you.

### Set up a new environment

See the README, "Environments". In short:
1. commit `env/<domain>.env` with the root's subject, and the lists in `host/<domain>/`;
2. on that environment's maestro, run the scripts in the README's order with
   `DOMAIN_NAME=<domain>`;
3. set up its revocation lists.

## 7. Reading a certificate

Show the parts you usually need:

```sh
openssl x509 -in <file>.crt -noout -subject -issuer -serial -startdate -enddate \
  -ext subjectAltName,basicConstraints,extendedKeyUsage,crlDistributionPoints
```

What to look for:

| Line | Look for |
|---|---|
| `subject=` | The host's full name in `CN=` |
| `issuer=` | `CN=Lab Root CA` for a host; the sub-CA for a pod |
| `serial=` | The number you give `pki-crl.sh revoke` |
| `notBefore=`, `notAfter=` | Valid from and until |
| `Subject Alternative Name` | **Every** name and address clients use |
| `Basic Constraints` | `CA:FALSE` for a host; `CA:TRUE` only for the root and sub-CAs |
| `Extended Key Usage` | `TLS Web Server Authentication` for a server |
| `CRL Distribution Points` | `http://pki.<domain>/crl/root.crl`. Without it, the certificate can't be revoked in practice. |

Check that it chains to the root, and isn't revoked:

```sh
openssl verify -CAfile $D/ca/ca.cert.pem <file>.crt                              # "OK"
openssl verify -crl_check -crl_download -CAfile $D/ca/ca.cert.pem <file>.crt     # also not revoked
```

Check that a private key belongs to a certificate. The two outputs must be identical:

```sh
openssl x509 -in <file>.crt -noout -pubkey | sha256sum
openssl pkey -in <file>.key -pubout | sha256sum
```

See what a server actually sends:

```sh
openssl s_client -connect app5.lab.local:443 -servername app5.lab.local \
  -CAfile $D/ca/ca.cert.pem </dev/null 2>/dev/null | grep -E 'subject=|issuer=|Verify return code'
```

`Verify return code: 0 (ok)` means a client that trusts our root accepts it.

## 8. When something goes wrong

**From the scripts:**

| Message | Meaning | What to do |
|---|---|---|
| `There is already a certificate for /C=.../CN=...` | The root has a valid certificate with the same subject | Revoke the old one first ("Replace a host's certificate") |
| `The ... field is different between CA certificate (...) and the request (...)` | The request's C, ST or O doesn't match the root | Don't set `CSR_COUNTRY`, `CSR_STATE` or `CSR_ORG`; the script copies them from the root |
| `Unable to read CA key ... (wrong passphrase ...)` | The passphrase was wrong | Run it again |
| `Certificate already exists, NOT overwriting` | The host already has a certificate | Nothing, if you didn't mean to replace it. Otherwise follow "Replace a host's certificate". |
| `CSR not found: .../csr/<name>.csr` | `sign.list` names a host that `generate_host_key_csr.sh` hasn't processed, or the names differ | Use the same short name (first field) in both lists, and run `generate_host_key_csr.sh` first |
| `DOMAIN_NAME environment variable is not set` | The scripts don't know which environment | `export DOMAIN_NAME=lab.local` |
| `unknown setting ... in env/<domain>.env` | A typo in the settings file | Fix the name; the message lists the known ones |
| `CRL ... expires in N days` or `EXPIRED` | The root's revocation list needs renewing | "Renew the root's revocation list" |

**From clients:**

| Message | Usually means |
|---|---|
| `unable to get local issuer certificate`, `self-signed certificate in certificate chain`, "not trusted" | The client doesn't have our root in its trust store, or the server doesn't send its full chain |
| `no alternative certificate subject name matches`, `hostname mismatch`, `ERR_CERT_COMMON_NAME_INVALID` | The name used to connect isn't in the certificate's SAN. Add it to the host list, then replace the certificate. |
| `certificate has expired` | Replace it, or check the client's clock |
| `certificate revoked` | It was revoked; install its replacement |
| `The revocation function was unable to check revocation` (Windows) | The client can't fetch `http://pki.<domain>/crl/...`: check DNS, maestro's nginx, or the list's expiry |

## 9. Glossary

| Term | Meaning |
|---|---|
| CA (certificate authority) | Whoever signs certificates. Ours: the root on maestro, and the sub-CA in the cluster. |
| Certificate | A public key bound to a name, signed by a CA. Public. |
| Chain, full chain | A certificate followed by the CA certificates up to the root |
| CN (common name) | The main name in the subject. Clients use the SAN instead. |
| CRL (certificate revocation list) | A CA's signed list of revoked serial numbers |
| CSR (certificate signing request) | A public key and names, sent to a CA to be signed. Contains no secret. |
| DER, PEM | Binary and text forms of the same certificate data |
| EKU (extended key usage) | What a certificate may be used for: server, client and so on |
| Intermediate CA, sub-CA | A CA certified by the root, which signs leaf certificates |
| Key pair | A private key and its public key, made together |
| Leaf certificate | An end certificate for a server, client or pod. It can't sign. |
| Name constraints | Limits on which names a sub-CA may sign for |
| PKCS#12, `.p12` | A file with a private key and its certificates, protected by a password |
| Private key | The secret half of a key pair. Never shared. |
| Public key | The shareable half; checks signatures made with the private key |
| Revocation | Cancelling a certificate before it expires |
| Root CA | The top CA, which signs its own certificate. Trusted because we install it everywhere. |
| SAN (subject alternative name) | Every name and IP address a certificate is valid for |
| Serial number | A certificate's unique number within its CA |
| Signature | Proof, made with a private key, that something came from the key's owner and wasn't changed |
| Subject | Who a certificate is for (C, ST, L, O, OU, CN) |
| Trust store | The list of root CAs a computer or program trusts |
| X.509 | The standard that defines certificates |
