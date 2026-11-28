# Commands to run in the air-gapped environment

Claude writes here the commands it needs run on maestro or another air-gapped host, and the user
pulls the repository, runs them and pastes the output back. Once a set has been run, the next set
replaces it: git history keeps the old ones.

Run from `/srv/tuningfork` on maestro, as root, unless a step says otherwise.

---

## 2026-11-28: revocation lists on maestro (set up and test)

**Why:** maestro must serve `http://pki.lab.local/crl/root.crl` before lab's certificates are
rebuilt, so every new certificate's revocation address works from the start. Background:
[scripts/certificates/README.md](scripts/certificates/README.md), "Revocation lists".

**Done:** the DNS alias `pki.lab.local` → `maestro.lab.local`.

### 1. Pull, and check the name and lab's root

The pull moves `host.list` and `sign.list` to `scripts/certificates/host/lab.local/`. If
`git status` shows local changes to them on maestro, commit or copy them first.

```sh
cd /srv/tuningfork && git status --short scripts/certificates && git pull
getent hosts pki.lab.local
# Should match ROOT_* in scripts/certificates/env/lab.local.env: C=CA, ST=British Columbia,
# L=Richmond, O=Lab Org, CN=Lab Root CA
openssl x509 -in /srv/security/certificates/files/lab.local/ca/ca.cert.pem -noout -subject
grep -n '^dir' /srv/security/certificates/files/lab.local/ca/openssl.cnf
```

### 2. Publish folder and SELinux label

```sh
install -d -m 0755 /srv/pki /srv/pki/lab.local /srv/pki/lab.local/crl /srv/pki/lab.local/certs
semanage fcontext -a -t httpd_sys_content_t '/srv/pki(/.*)?'
restorecon -Rv /srv/pki
```

### 3. nginx

Make repo.conf's servers the defaults, then add the PKI site:

```sh
cp -p /etc/nginx/conf.d/repo.conf /root/repo.conf.bak-$(date +%F)
sed -i -e 's/^\([[:space:]]*listen[[:space:]]\+80\);/\1 default_server;/' \
       -e 's/^\([[:space:]]*listen[[:space:]]\+443 ssl\);/\1 default_server;/' /etc/nginx/conf.d/repo.conf
grep -n listen /etc/nginx/conf.d/repo.conf
cp scripts/certificates/crl/nginx-pki.conf /etc/nginx/conf.d/pki.conf
nginx -t && systemctl reload nginx
```

### 4. Script and daily timer

```sh
install -m 0755 scripts/certificates/crl/pki-crl.sh /usr/local/sbin/pki-crl
install -m 0644 scripts/certificates/crl/pki-crl@.service scripts/certificates/crl/pki-crl@.timer /etc/systemd/system/
restorecon -v /usr/local/sbin/pki-crl /etc/systemd/system/pki-crl@.service /etc/systemd/system/pki-crl@.timer
ls -Z /usr/local/sbin/pki-crl
systemctl daemon-reload
systemctl enable --now pki-crl@lab.local.timer
```

### 5. The root's first list

This asks for the root key's passphrase:

```sh
DOMAIN_NAME=lab.local scripts/certificates/crl/pki-crl.sh gen root
curl -sI http://pki.lab.local/crl/root.crl | grep -E '^HTTP|Content-Type'
curl -sI http://pki.lab.local/certs/root.crt | grep -E '^HTTP|Content-Type'
curl -s http://pki.lab.local/crl/root.crl | openssl crl -inform DER -noout -issuer -crlnumber -lastupdate -nextupdate
ls -Z /srv/pki/lab.local/crl/
```

### 6. The mirror still answers as before

```sh
curl -sI http://maestro/ | head -1
curl -sI http://maestro.lab.local/ | head -1
curl -sI --cacert /srv/security/certificates/files/lab.local/ca/ca.cert.pem https://maestro/ | head -1
curl -sI http://pki.lab.local/ | head -1        # 404: the PKI site serves only /crl/ and /certs/
```

### 7. The timer's service, once by hand

There is no sub-CA with a revocation database yet, so `gen-subcas` finds none. `check` should
report the root's list valid for 364 days.

```sh
systemctl start pki-crl@lab.local.service; systemctl status pki-crl@lab.local.service --no-pager | head -5
journalctl -u pki-crl@lab.local.service --no-pager -n 10
systemctl list-timers 'pki-crl@*' --no-pager
```

### 8. End-to-end test with a throwaway certificate

This makes `crltest.lab.local` through the real scripts:
1. a key and CSR, with C, ST and O read from the root, and L and OU from `env/lab.local.env`;
2. signing by the root;
3. a check against the list fetched over HTTP;
4. revocation, then the same check again.

`sign.sh` and `revoke` each ask for the root key's passphrase, and `revoke` asks you to type
`yes`. The test certificate stays in the root's database, as revoked.

```sh
F=/srv/security/certificates/files
ROOT=$F/lab.local/ca/ca.cert.pem
T=$F/lab.local/crltest
echo 'crltest|crltest.lab.local|DNS:crltest.lab.local|serverAuth' > /root/crltest.host.list
echo 'crltest|server_cert' > /root/crltest.sign.list
DOMAIN_NAME=lab.local scripts/certificates/host/generate_host_key_csr.sh /root/crltest.host.list 2>&1 | grep -E 'DN attributes|Settings|ERROR'
DOMAIN_NAME=lab.local scripts/certificates/host/sign.sh /root/crltest.sign.list 2>&1 | grep -E 'CRL|Signed|ERROR|WARN'
openssl x509 -in $T/crltest.crt -noout -subject -ext crlDistributionPoints

# Before: OK. The list is fetched from the address in the certificate.
openssl verify -crl_check -crl_download -CAfile $ROOT $T/crltest.crt

DOMAIN_NAME=lab.local scripts/certificates/crl/pki-crl.sh revoke root cessationOfOperation $T/crltest.crt

# After: "certificate revoked".
openssl verify -crl_check -crl_download -CAfile $ROOT $T/crltest.crt

rm -f /root/crltest.host.list /root/crltest.sign.list $F/csr/crltest.csr
mv $T /root/crltest-revoked
```

**Optional, on a Windows machine that trusts the root:** copy `/root/crltest-revoked/crltest.crt`
there and run `certutil -verify -urlfetch crltest.crt`. It should fetch
`http://pki.lab.local/crl/root.crl` and report the certificate revoked.

**Paste back:** the output of steps 1 and 3 to 8.
