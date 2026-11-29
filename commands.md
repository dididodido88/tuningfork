# Commands to run in the air-gapped environment

Claude writes here the commands it needs run on maestro or another air-gapped host, and the user
pulls the repository, runs them and pastes the output back. Once a set has been run, the next set
replaces it: git history keeps the old ones.

Run from `/srv/tuningfork` on maestro, as root, unless a step says otherwise.

---

## 2026-11-29: what the root has signed, before the lab rebuild

**Done (2026-11-29):** revocation lists on maestro.
- `http://pki.lab.local/crl/root.crl` is served, with CRL 0x1001, valid until Nov 2027. It lists
  dc1 and dc2 (revoked 2026-11-14, no reason given) and crltest (`cessationOfOperation`).
- The daily `pki-crl@lab.local.timer` is enabled; the test certificate is cleaned up.

**Why:** the rebuild revokes each old certificate as `superseded` before its subject is signed
again (the root's database has `unique_subject = yes`). That needs a list of the 32 still-valid
certificates, so the set can be split into those replaced by the rebuild and those that stay,
for example certificates of hosts that aren't destroyed.

### 1. The valid certificates

Serial, expiry, and subject; then which ones have a folder with a key:

```sh
F=/srv/security/certificates/files
awk -F'\t' '$1 == "V" { print $4, $2, $6 }' $F/lab.local/ca/index.txt
ls -d $F/lab.local/*/ | xargs -n1 basename
```

**Paste back:** the output of step 1, and say which hosts are **not** destroyed in the rebuild.
