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

**Before you start:** add an A record `pki.lab.local` → maestro (192.168.70.100) in AD DNS.

### 1. Pull, and check the name resolves

```sh
cd /srv/tuningfork && git pull
getent hosts pki.lab.local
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

This signs `crltest.lab.local` with the root, checks it against the list fetched over HTTP, then
revokes it and checks again. `sign.sh` and `revoke` each ask for the root key's passphrase, and
`revoke` asks you to type `yes`. The test certificate stays in the root's database, as revoked.

```sh
F=/srv/security/certificates/files
ROOT=$F/lab.local/ca/ca.cert.pem
T=$F/lab.local/crltest.lab.local
SUBJ=$(openssl x509 -in $ROOT -noout -subject -nameopt sep_multiline,sname,utf8 \
  | awk '/^ +(C|ST|O)=/ { sub(/^ +/, ""); printf "/%s", $0 }')
install -d -m 0700 $T
openssl req -new -newkey rsa:4096 -nodes -keyout $T/crltest.lab.local.key \
  -subj "$SUBJ/CN=crltest.lab.local" -addext "subjectAltName=DNS:crltest.lab.local" \
  -out $F/csr/crltest.lab.local.csr
echo 'crltest.lab.local|server_cert' > /root/crltest.list
DOMAIN_NAME=lab.local scripts/certificates/host/sign.sh /root/crltest.list 2>&1 | grep -E 'CRL|Signed|ERROR|WARN'
openssl x509 -in $T/crltest.lab.local.crt -noout -ext crlDistributionPoints

# Before: OK. The list is fetched from the address in the certificate.
openssl verify -crl_check -crl_download -CAfile $ROOT $T/crltest.lab.local.crt

DOMAIN_NAME=lab.local scripts/certificates/crl/pki-crl.sh revoke root cessationOfOperation $T/crltest.lab.local.crt

# After: "certificate revoked".
openssl verify -crl_check -crl_download -CAfile $ROOT $T/crltest.lab.local.crt

rm -f /root/crltest.list $F/csr/crltest.lab.local.csr
mv $T /root/crltest.lab.local-revoked
```

**Optional, on a Windows machine that trusts the root:** copy
`/root/crltest.lab.local-revoked/crltest.lab.local.crt` there and run
`certutil -verify -urlfetch crltest.lab.local.crt`. It should fetch
`http://pki.lab.local/crl/root.crl` and report the certificate revoked.

**Paste back:** the output of steps 1 and 3 to 8.
