# Commands to run in the air-gapped environment

Claude writes here the commands it needs run on maestro or another air-gapped host, and the user
pulls the repository, runs them and pastes the output back. Once a set has been run, the next set
replaces it: git history keeps the old ones.

Run from `/srv/tuningfork` on maestro, as root, unless a step says otherwise.

---

## 2026-11-28: CRL plan, root CA database settings

**Why:** the root's database is expected to refuse a second valid certificate with the same
subject (`unique_subject = yes`). If so, the rebuild must revoke the old host certificates and
the old `app-cluster-ca` before their replacements are signed.

```sh
cat /srv/security/certificates/files/lab.local/ca/index.txt.attr
```

**Paste back:** the output.
