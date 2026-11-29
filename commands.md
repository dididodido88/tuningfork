# Commands to run in the air-gapped environment

Claude writes here the commands it needs run on maestro or another air-gapped host, and the user
pulls the repository, runs them and pastes the output back. Once a set has been run, the next set
replaces it: git history keeps the old ones.

Run from `/srv/tuningfork` on maestro, as root, unless a step says otherwise.

---

## 2026-11-29: revocation lists, follow-up checks

**Done (2026-11-29):** revocation lists on maestro.
- `http://pki.lab.local/crl/root.crl` is served as `application/pkix-crl`, with CRL 0x1001, valid until
  Nov 2027.
- The mirror still answers on `maestro` and `maestro.lab.local` over HTTP and HTTPS.
- The daily `pki-crl@lab.local.timer` is enabled, and its service runs cleanly.
- `crltest.lab.local` showed OK before revocation and "certificate revoked" after, with the list fetched
  from the address in the certificate.

### 1. Clean up the test certificate (end of the last set's step 8)

```sh
F=/srv/security/certificates/files
rm -f /root/crltest.host.list /root/crltest.sign.list $F/csr/crltest.csr
mv $F/lab.local/crltest /root/crltest-revoked
```

### 2. The certificates already revoked in the root's database

The first list reported 2 revoked before the test. These commands show which ones and why. This
matters for the lab rebuild, where every old certificate is revoked as `superseded`:

```sh
awk -F'\t' '$1 == "R" { print $4, $3, $6 }' /srv/security/certificates/files/lab.local/ca/index.txt
awk -F'\t' '$1 == "V" { n++ } END { print n+0, "still valid" }' /srv/security/certificates/files/lab.local/ca/index.txt
```

**Paste back:** the output of step 2.
