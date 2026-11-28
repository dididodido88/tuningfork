#!/usr/bin/env bash
#
# pki-crl.sh - Certificate revocation lists (CRLs) of an environment's internal PKI.
#
# The root CA and each cert-manager sub-CA publish a CRL, which maestro's nginx serves over plain
# HTTP (nginx-pki.conf in this folder):
#   http://pki.<DOMAIN_NAME>/crl/root.crl        signed by the root: host certificates and sub-CAs
#   http://pki.<DOMAIN_NAME>/crl/<sub-CA>.crl    signed by a sub-CA: certificates cert-manager issued
#   http://pki.<DOMAIN_NAME>/certs/<name>.crt    each CA's own certificate (DER)
# host/sign.sh and subCA/init-sub-ca.sh write the CRL's address into every certificate they sign,
# and the ClusterIssuer into every certificate cert-manager issues.
#
# Usage, as root on maestro:
#   DOMAIN_NAME=lab.local pki-crl.sh gen root          rebuild and publish the root's CRL
#   DOMAIN_NAME=lab.local pki-crl.sh gen <sub-CA>      the same for one sub-CA (e.g. app-cluster-ca)
#   DOMAIN_NAME=lab.local pki-crl.sh gen-subcas        every sub-CA with a revocation database (daily timer)
#   DOMAIN_NAME=lab.local pki-crl.sh revoke <root|sub-CA> <reason> <serial|certificate file>...
#   DOMAIN_NAME=lab.local pki-crl.sh check             CRLs and sub-CAs near expiry (daily timer)
#
# revoke:
#   - reason: unspecified, keyCompromise, CACompromise, affiliationChanged, superseded or
#     cessationOfOperation. A revocation can't be undone.
#   - root: a serial number (the certificate is then read from the root's newcerts/) or a file.
#   - sub-CA: a certificate file (e.g. tls.crt from the Secret). cert-manager signed it, so the
#     sub-CA's database learns of it only now.
#   - Lists what it will revoke and asks to confirm (ASSUME_YES=1 skips that), revokes, and then
#     rebuilds and publishes that CA's CRL once.
#
# check: exits 1 when a published CRL expires within CRL_WARN_DAYS, a CRL is missing, or a sub-CA
# has less than SUBCA_WARN_DAYS left (its renewal is due: ansible/docs/cert-manager-sub-ca-renewal.md).
# A sub-CA already replaced is marked with an empty file <sub-CA>/db/retired: its CRL is still
# rebuilt, but its renewal isn't reported.
#
# Files:
#   root     reads  <CERT_BASE_DIR>/ca/{openssl.cnf,private/ca.key.pem,ca.cert.pem,index.txt}
#            writes <CERT_BASE_DIR>/ca/crlnumber, ca/crl/root.crl.pem
#   sub-CA   reads  <CERT_BASE_DIR>/<sub-CA>/{<sub-CA>.key,<sub-CA>.crt,db/openssl.cnf,db/index.txt}
#            (db/ is made by subCA/init-sub-ca.sh); writes db/crlnumber, db/<sub-CA>.crl.pem
#   both     publish <PKI_PUBLISH_DIR>/crl/<name>.crl and <PKI_PUBLISH_DIR>/certs/<name>.crt
#            (DER, 0644, replaced atomically so nginx never serves half a file)
# The CA's own openssl.cnf is never edited: this script signs with a temporary copy that adds the
# CRL settings (crlnumber, crl_ext) and sets dir to the CA's folder.
#
# Environment:
#   DOMAIN_NAME       required, e.g. lab.local
#   ROOT_CRL_DAYS     validity of the root's CRL, default 365 (decided 2026-11-28: renewed by hand)
#   SUBCA_CRL_DAYS    validity of a sub-CA's CRL, default 30 (rebuilt daily by the timer)
#   CRL_WARN_DAYS     check: warn when the root's CRL expires within this many days, default 30
#   SUBCA_CRL_WARN_DAYS  check: warn when a sub-CA's CRL expires within this many days, default 23
#                     (the daily rebuild has failed for a week)
#   SUBCA_WARN_DAYS   check: warn when a sub-CA has less left, default 2645 (7 years + 90 days:
#                     leaves are valid 7 years and must not outlive their sub-CA)
#   CA_PASSPHRASE     the root key's passphrase (passed to openssl as env:); or CA_PASS_FILE, a
#                     file holding it; otherwise you are prompted once
#   ASSUME_YES=1      revoke without asking
#   CERT_BASE_DIR, CA_DIR, CA_CONF, CA_KEY, CA_CERT, PKI_PUBLISH_DIR   relocate the paths above
#
# Why the lifetimes: a client keeps a CRL until its next update, so a revocation reaches it at the
# latest after one CRL lifetime. Once a CRL expires, clients that enforce revocation refuse every
# certificate of that CA, so check runs daily.

set -uo pipefail
umask 077

# ----------------------------------------------------------------------------
# Configuration
# ----------------------------------------------------------------------------
if [[ -z "${DOMAIN_NAME:-}" ]]; then
    echo "[ERROR] DOMAIN_NAME environment variable is not set (e.g. DOMAIN_NAME=lab.local)." >&2
    exit 2
fi

CERT_BASE_DIR="${CERT_BASE_DIR:-/srv/security/certificates/files/$DOMAIN_NAME}"
CA_DIR="${CA_DIR:-${CERT_BASE_DIR}/ca}"
CA_CONF="${CA_CONF:-${CA_DIR}/openssl.cnf}"
CA_KEY="${CA_KEY:-${CA_DIR}/private/ca.key.pem}"
CA_CERT="${CA_CERT:-${CA_DIR}/ca.cert.pem}"
PKI_PUBLISH_DIR="${PKI_PUBLISH_DIR:-/srv/pki/$DOMAIN_NAME}"

ROOT_CRL_DAYS="${ROOT_CRL_DAYS:-365}"
SUBCA_CRL_DAYS="${SUBCA_CRL_DAYS:-30}"
CRL_WARN_DAYS="${CRL_WARN_DAYS:-30}"
SUBCA_CRL_WARN_DAYS="${SUBCA_CRL_WARN_DAYS:-23}"
SUBCA_WARN_DAYS="${SUBCA_WARN_DAYS:-2645}"
ASSUME_YES="${ASSUME_YES:-0}"

DIGEST="sha256"
REASONS="unspecified keyCompromise CACompromise affiliationChanged superseded cessationOfOperation"

# ----------------------------------------------------------------------------
# Logging helpers (as in host/sign.sh)
# ----------------------------------------------------------------------------
if [[ -t 1 ]]; then
    C_RESET=$'\033[0m'; C_RED=$'\033[31m'; C_GREEN=$'\033[32m'
    C_YELLOW=$'\033[33m'; C_BLUE=$'\033[34m'; C_CYAN=$'\033[36m'
else
    C_RESET=""; C_RED=""; C_GREEN=""; C_YELLOW=""; C_BLUE=""; C_CYAN=""
fi

_log() {  # _log COLOR LEVEL MESSAGE...
    local color="$1" level="$2"; shift 2
    printf '%s [%s%-7s%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$color" "$level" "$C_RESET" "$*"
}
log_info()    { _log "$C_BLUE"   "INFO"    "$@"; }
log_ok()      { _log "$C_GREEN"  "OK"      "$@"; }
log_warn()    { _log "$C_YELLOW" "WARN"    "$@" >&2; }
log_error()   { _log "$C_RED"    "ERROR"   "$@" >&2; }
log_created() { _log "$C_GREEN"  "CREATED" "$@"; }

log_output() {  # log_output LEVEL_FUNC TEXT
    local fn="$1" text="$2" l
    while IFS= read -r l; do
        [[ -n "$l" ]] && "$fn" "    openssl: $l"
    done <<< "$text"
}

usage() {
    sed -n '/^# Usage/,/^#   DOMAIN_NAME=lab.local pki-crl.sh check/p' "$0" | sed 's/^# \{0,1\}//' >&2
    exit 2
}

# ----------------------------------------------------------------------------
# Utility functions
# ----------------------------------------------------------------------------
WORK_DIR=""
cleanup() {
    [[ -n "$WORK_DIR" && -d "$WORK_DIR" ]] && rm -rf "$WORK_DIR"
    unset CA_PASSPHRASE 2>/dev/null || true
}
trap cleanup EXIT
trap 'log_error "Interrupted."; exit 130' INT TERM

is_valid_name() { [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; }
is_number()     { [[ "$1" =~ ^[0-9]+$ ]] && (( $1 > 0 )); }

# Days from now until an openssl date ("Nov 25 07:12:00 2036 GMT"); empty if unreadable.
days_until() {
    local epoch
    epoch="$(date -d "$1" +%s 2>/dev/null)" || return 0
    echo $(( (epoch - $(date +%s)) / 86400 ))
}

# Take the lock file $1 on fd 9, or fail (as host/sign.sh does for the root's database).
take_lock() {
    command -v flock >/dev/null 2>&1 || return 0
    if ! { exec 9>"$1"; } 2>/dev/null; then
        log_warn "Could not create lock file $1; continuing without a lock"
        return 0
    fi
    if ! flock -n 9; then
        log_error "Another run is using this CA's database (lock: $1)"
        return 1
    fi
}

# Label what nginx serves (the install steps add the fcontext rule for /srv/pki).
relabel() {
    command -v restorecon >/dev/null 2>&1 && restorecon -R "$PKI_PUBLISH_DIR" 2>/dev/null
    return 0
}

# ----------------------------------------------------------------------------
# The CA a command works on: sets CA_KIND, C_NAME, C_DIR, C_CONF, C_KEY, C_CERT, C_DAYS, C_PEM, C_LOCK
# ----------------------------------------------------------------------------
select_ca() {
    local name="$1" d
    if [[ "$name" == "root" ]]; then
        CA_KIND="root"; C_NAME="root"; C_DIR="$CA_DIR"; C_CONF="$CA_CONF"
        C_KEY="$CA_KEY"; C_CERT="$CA_CERT"; C_DAYS="$ROOT_CRL_DAYS"
        C_PEM="${CA_DIR}/crl/root.crl.pem"; C_LOCK="${CA_DIR}/.sign_csr.lock"
    else
        if ! is_valid_name "$name" || [[ "$name" == "ca" ]]; then
            log_error "Invalid CA name '$name' (root, or a sub-CA's SUBCA_NAME)"
            return 1
        fi
        d="${CERT_BASE_DIR}/${name}"
        CA_KIND="subca"; C_NAME="$name"; C_DIR="${d}/db"; C_CONF="${d}/db/openssl.cnf"
        C_KEY="${d}/${name}.key"; C_CERT="${d}/${name}.crt"; C_DAYS="$SUBCA_CRL_DAYS"
        C_PEM="${d}/db/${name}.crl.pem"; C_LOCK="${d}/db/.lock"
        if [[ ! -f "$C_CONF" ]]; then
            log_error "Sub-CA '$name' has no revocation database ($C_CONF)."
            log_error "init-sub-ca.sh makes it; a sub-CA made before that can't publish a CRL: replace it."
            return 1
        fi
    fi
    local f
    for f in "$C_CONF" "$C_KEY" "$C_CERT" "${C_DIR}/index.txt"; do
        if [[ ! -r "$f" ]]; then
            log_error "[$C_NAME] Required file not found or not readable: $f"
            return 1
        fi
    done
    if ! is_number "$C_DAYS"; then
        log_error "[$C_NAME] CRL validity must be a positive number of days (got '$C_DAYS')"
        return 1
    fi
    return 0
}

# ----------------------------------------------------------------------------
# CA key passphrase (root only; sub-CA keys are unencrypted)
# ----------------------------------------------------------------------------
PASSIN_ARGS=()
setup_passin() {
    PASSIN_ARGS=()
    if [[ "$CA_KIND" == "subca" ]]; then
        :   # unencrypted (cert-manager needs it so); the root's passphrase is never offered to it
    elif [[ -n "${CA_PASSPHRASE:-}" ]]; then
        :
    elif [[ -n "${CA_PASS_FILE:-}" ]]; then
        if [[ ! -r "$CA_PASS_FILE" ]]; then
            log_error "CA_PASS_FILE is not readable: $CA_PASS_FILE"
            return 1
        fi
        PASSIN_ARGS=(-passin "file:${CA_PASS_FILE}")
    elif grep -q "ENCRYPTED" "$C_KEY" 2>/dev/null; then
        if [[ -t 0 && -t 2 ]]; then
            read -r -s -p "Enter passphrase for CA key ${C_KEY}: " CA_PASSPHRASE
            echo >&2
        else
            log_error "[$C_NAME] CA key is encrypted and no terminal is available. Set CA_PASSPHRASE or CA_PASS_FILE."
            return 1
        fi
    fi
    if [[ "$CA_KIND" == "root" && -n "${CA_PASSPHRASE:-}" ]]; then
        export CA_PASSPHRASE
        PASSIN_ARGS=(-passin env:CA_PASSPHRASE)
    fi

    # The key must unlock and belong to the CA's certificate.
    local pub_key pub_cert
    pub_key="$(openssl pkey -in "$C_KEY" -pubout "${PASSIN_ARGS[@]+"${PASSIN_ARGS[@]}"}" 2>/dev/null)"
    pub_cert="$(openssl x509 -in "$C_CERT" -noout -pubkey 2>/dev/null)"
    if [[ -z "$pub_key" ]]; then
        log_error "[$C_NAME] Unable to read the CA key (wrong passphrase?): $C_KEY"
        return 1
    fi
    if [[ "$pub_key" != "$pub_cert" ]]; then
        log_error "[$C_NAME] CA key does not match the CA certificate ($C_KEY vs $C_CERT)"
        return 1
    fi
    return 0
}

# ----------------------------------------------------------------------------
# Temporary config: the CA's own, with dir pinned to the CA's folder and the CRL settings added.
# ----------------------------------------------------------------------------
build_conf() {
    local out="$1"
    if [[ "$C_DIR" =~ [\$\"\\] ]]; then
        log_error "[$C_NAME] The CA's folder contains a character this script cannot write into a config (\$ \" or \\)"
        return 1
    fi
    awk -v dir="$C_DIR" '
        /^[ \t]*\[/ {
            name = $0
            sub(/^[ \t]*\[[ \t]*/, "", name)
            sub(/[ \t]*\].*$/, "", name)
            skip = (name == "crl_ext")
            if (skip) next
            in_ca = (name == "CA_default")
            print
            if (in_ca) {
                print "dir            = " dir
                print "crlnumber      = $dir/crlnumber"
                print "crl_extensions = crl_ext"
                seen = 1
            }
            next
        }
        skip { next }
        in_ca && /^[ \t]*(dir|crlnumber|crl_extensions)[ \t]*=/ { next }
        { print }
        END {
            print ""
            print "[ crl_ext ]"
            print "authorityKeyIdentifier = keyid:always"
            if (!seen) exit 3
        }
    ' "$C_CONF" > "$out"
    local rc=$?
    if (( rc == 3 )); then
        log_error "[$C_NAME] No [ CA_default ] section in $C_CONF"
        return 1
    elif (( rc != 0 )); then
        log_error "[$C_NAME] Unable to build the temporary OpenSSL config"
        return 1
    fi
    if [[ ! -f "${C_DIR}/crlnumber" ]]; then
        if ! echo "1000" > "${C_DIR}/crlnumber"; then
            log_error "[$C_NAME] Unable to create ${C_DIR}/crlnumber"
            return 1
        fi
        log_created "[$C_NAME] CRL number file created: ${C_DIR}/crlnumber"
    fi
    return 0
}

# Write $1 to $2 through a temporary file in $2's folder, then rename: readers see the old or the
# new file, never half of one.
publish_file() {
    local src="$1" dest="$2" tmp
    tmp="$(mktemp "$(dirname "$dest")/.$(basename "$dest").XXXXXX")" || return 1
    if ! cat "$src" > "$tmp" || ! chmod 0644 "$tmp" || ! mv -f "$tmp" "$dest"; then
        rm -f "$tmp"
        return 1
    fi
    return 0
}

# ----------------------------------------------------------------------------
# Build, check and publish the CRL of the selected CA. Expects the lock and PASSIN_ARGS.
# ----------------------------------------------------------------------------
gen_crl() {
    local conf="${WORK_DIR}/${C_NAME}.cnf" pem="${WORK_DIR}/${C_NAME}.crl.pem"
    local der="${WORK_DIR}/${C_NAME}.crl" cder="${WORK_DIR}/${C_NAME}.crt" out rc

    build_conf "$conf" || return 1
    rm -f "$pem" "$der" "$cder"

    log_info "[$C_NAME] Building the CRL (${C_DAYS} days) ..."
    out="$(cd "$C_DIR" && openssl ca -gencrl \
            -config "$conf" \
            -keyfile "$C_KEY" \
            -cert "$C_CERT" \
            -md "$DIGEST" \
            -crldays "$C_DAYS" \
            -out "$pem" \
            "${PASSIN_ARGS[@]+"${PASSIN_ARGS[@]}"}" 2>&1)"
    rc=$?
    if (( rc != 0 )) || [[ ! -s "$pem" ]]; then
        log_error "[$C_NAME] openssl ca -gencrl failed (exit $rc)"
        log_output log_error "$out"
        return 1
    fi

    # The CRL's signature must verify against the CA's certificate.
    out="$(openssl crl -in "$pem" -noout -CAfile "$C_CERT" 2>&1)"
    if ! grep -q "verify OK" <<< "$out"; then
        log_error "[$C_NAME] The new CRL does not verify against $C_CERT"
        log_output log_error "$out"
        return 1
    fi

    if ! openssl crl -in "$pem" -outform DER -out "$der" 2>/dev/null \
            || ! openssl x509 -in "$C_CERT" -outform DER -out "$cder" 2>/dev/null; then
        log_error "[$C_NAME] Unable to convert the CRL or the CA certificate to DER"
        return 1
    fi

    # Keep a PEM copy next to the CA's database, then publish.
    if ! mkdir -p "$(dirname "$C_PEM")" || ! publish_file "$pem" "$C_PEM"; then
        log_error "[$C_NAME] Unable to write $C_PEM"
        return 1
    fi
    if ! install -d -m 0755 "$PKI_PUBLISH_DIR" "${PKI_PUBLISH_DIR}/crl" "${PKI_PUBLISH_DIR}/certs"; then
        log_error "Unable to create the publish folders under $PKI_PUBLISH_DIR"
        return 1
    fi
    if ! publish_file "$der" "${PKI_PUBLISH_DIR}/crl/${C_NAME}.crl" \
            || ! publish_file "$cder" "${PKI_PUBLISH_DIR}/certs/${C_NAME}.crt"; then
        log_error "[$C_NAME] Unable to publish into $PKI_PUBLISH_DIR"
        return 1
    fi
    relabel

    local num next revoked
    num="$(openssl crl -in "$pem" -noout -crlnumber | cut -d= -f2)"
    next="$(openssl crl -in "$pem" -noout -nextupdate | cut -d= -f2)"
    revoked="$(openssl crl -in "$pem" -noout -text | grep -c 'Serial Number:')"
    log_ok "[$C_NAME] CRL ${num} published: ${PKI_PUBLISH_DIR}/crl/${C_NAME}.crl (${revoked} revoked; next update ${next})"
    return 0
}

# ----------------------------------------------------------------------------
# Commands
# ----------------------------------------------------------------------------
cmd_gen() {
    [[ $# -eq 1 ]] || usage
    select_ca "$1" || return 2
    take_lock "$C_LOCK" || return 2
    setup_passin || return 2
    gen_crl || return 1
}

cmd_gen_subcas() {
    [[ $# -eq 0 ]] || usage
    local conf name total=0 failed=0
    shopt -s nullglob
    for conf in "${CERT_BASE_DIR}"/*/db/openssl.cnf; do
        name="$(basename "$(dirname "$(dirname "$conf")")")"
        ((total++))
        if ! select_ca "$name" || ! take_lock "$C_LOCK" || ! setup_passin || ! gen_crl; then
            ((failed++))
        fi
    done
    shopt -u nullglob
    log_info "Sub-CA CRLs: ${total} found, $((total - failed)) published, ${failed} failed"
    (( failed == 0 ))
}

cmd_revoke() {
    [[ $# -ge 3 ]] || usage
    local ca="$1" reason="$2"; shift 2
    if [[ " $REASONS " != *" $reason "* ]]; then
        log_error "Unknown reason '$reason'; use one of: $REASONS"
        return 2
    fi
    select_ca "$ca" || return 2

    # Resolve each target to a certificate file issued by this CA.
    local -a files=()
    local t f serial subject end out
    for t in "$@"; do
        if [[ -f "$t" ]]; then
            f="$t"
        elif [[ "$CA_KIND" == "root" && "$t" =~ ^[0-9A-Fa-f]+$ ]]; then
            f="${CA_DIR}/newcerts/${t^^}.pem"
            if [[ ! -f "$f" ]]; then
                log_error "[$C_NAME] No certificate with serial $t in ${CA_DIR}/newcerts/"
                return 2
            fi
        else
            log_error "[$C_NAME] '$t' is not a certificate file$([[ "$CA_KIND" == "root" ]] && echo " or a serial number")"
            return 2
        fi
        if ! openssl x509 -in "$f" -noout >/dev/null 2>&1; then
            log_error "[$C_NAME] Not a PEM certificate: $f"
            return 2
        fi
        if ! out="$(openssl verify -no_check_time -partial_chain -CAfile "$C_CERT" "$f" 2>&1)"; then
            log_error "[$C_NAME] $f was not issued by this CA ($C_CERT):"
            log_output log_error "$out"
            return 2
        fi
        files+=("$f")
    done

    log_info "[$C_NAME] To revoke, reason ${reason}:"
    for f in "${files[@]}"; do
        serial="$(openssl x509 -in "$f" -noout -serial | cut -d= -f2)"
        subject="$(openssl x509 -in "$f" -noout -subject | sed 's/^subject= *//')"
        end="$(openssl x509 -in "$f" -noout -enddate | cut -d= -f2)"
        log_info "    serial ${serial}  ${subject:-<empty subject>}  (expires ${end})"
    done
    if [[ "$ASSUME_YES" != "1" ]]; then
        if [[ ! -t 0 ]]; then
            log_error "No terminal to confirm on; set ASSUME_YES=1 to revoke without asking."
            return 2
        fi
        local answer
        read -r -p "Revoke these ${#files[@]} certificate(s)? This can't be undone. Type yes: " answer
        if [[ "$answer" != "yes" ]]; then
            log_info "Nothing revoked."
            return 0
        fi
    fi

    take_lock "$C_LOCK" || return 2
    setup_passin || return 2
    local conf="${WORK_DIR}/${C_NAME}.cnf" rc done_count=0 failed=0
    build_conf "$conf" || return 1

    for f in "${files[@]}"; do
        serial="$(openssl x509 -in "$f" -noout -serial | cut -d= -f2)"
        out="$(cd "$C_DIR" && openssl ca \
                -config "$conf" \
                -keyfile "$C_KEY" \
                -cert "$C_CERT" \
                -revoke "$f" \
                -crl_reason "$reason" \
                "${PASSIN_ARGS[@]+"${PASSIN_ARGS[@]}"}" 2>&1)"
        rc=$?
        if grep -q "Already revoked" <<< "$out"; then
            log_info "[$C_NAME] Serial ${serial} was already revoked"
        elif (( rc != 0 )); then
            log_error "[$C_NAME] Revoking serial ${serial} failed (exit $rc)"
            log_output log_error "$out"
            ((failed++))
        else
            log_ok "[$C_NAME] Revoked serial ${serial} (${reason})"
            ((done_count++))
        fi
    done

    # Publish whatever was revoked, even if some failed.
    gen_crl || return 1
    log_info "[$C_NAME] ${done_count} revoked, ${failed} failed"
    (( failed == 0 ))
}

cmd_check() {
    [[ $# -eq 0 ]] || usage
    local problems=0 f name next left conf d end warn

    if ! is_number "$CRL_WARN_DAYS" || ! is_number "$SUBCA_CRL_WARN_DAYS" || ! is_number "$SUBCA_WARN_DAYS"; then
        log_error "CRL_WARN_DAYS, SUBCA_CRL_WARN_DAYS and SUBCA_WARN_DAYS must be positive numbers of days"
        return 2
    fi

    # Every CA must have a published CRL.
    local -a expected=()
    [[ -f "$CA_CERT" ]] && expected+=("root")
    shopt -s nullglob
    for conf in "${CERT_BASE_DIR}"/*/db/openssl.cnf; do
        expected+=("$(basename "$(dirname "$(dirname "$conf")")")")
    done
    for name in "${expected[@]}"; do
        if [[ ! -f "${PKI_PUBLISH_DIR}/crl/${name}.crl" ]]; then
            log_error "CRL of '${name}' is not published (${PKI_PUBLISH_DIR}/crl/${name}.crl): run gen ${name}"
            ((problems++))
        fi
    done

    # Each published CRL's next update.
    for f in "${PKI_PUBLISH_DIR}"/crl/*.crl; do
        name="$(basename "$f" .crl)"
        warn="$SUBCA_CRL_WARN_DAYS"; [[ "$name" == "root" ]] && warn="$CRL_WARN_DAYS"
        next="$(openssl crl -inform DER -in "$f" -noout -nextupdate 2>/dev/null | cut -d= -f2)"
        left="$(days_until "$next")"
        if [[ -z "$left" ]]; then
            log_error "CRL '${name}' can't be read: $f"
            ((problems++))
        elif (( left < 0 )); then
            log_error "CRL '${name}' EXPIRED on ${next}: clients that enforce revocation refuse its certificates. Run gen ${name}"
            ((problems++))
        elif (( left < warn )); then
            log_warn "CRL '${name}' expires in ${left} days (${next}): run gen ${name}"
            ((problems++))
        else
            log_ok "CRL '${name}' valid for ${left} more days (${next})"
        fi
    done

    # Each sub-CA's own expiry: its leaves (7 years) must not outlive it.
    for conf in "${CERT_BASE_DIR}"/*/db/openssl.cnf; do
        d="$(dirname "$(dirname "$conf")")"
        name="$(basename "$d")"
        if [[ -e "${d}/db/retired" ]]; then
            log_info "Sub-CA '${name}' is retired (db/retired); renewal not checked"
            continue
        fi
        end="$(openssl x509 -in "${d}/${name}.crt" -noout -enddate 2>/dev/null | cut -d= -f2)"
        left="$(days_until "$end")"
        if [[ -z "$left" ]]; then
            log_error "Sub-CA '${name}': can't read ${d}/${name}.crt"
            ((problems++))
        elif (( left < SUBCA_WARN_DAYS )); then
            log_warn "Sub-CA '${name}' has ${left} days left (expires ${end}): renew it (ansible/docs/cert-manager-sub-ca-renewal.md)"
            ((problems++))
        else
            log_ok "Sub-CA '${name}' valid for ${left} more days"
        fi
    done
    shopt -u nullglob

    if (( problems > 0 )); then
        log_warn "${problems} problem(s) found"
        return 1
    fi
    log_ok "All CRLs and sub-CAs are in date"
    return 0
}

# ----------------------------------------------------------------------------
# Main
# ----------------------------------------------------------------------------
main() {
    local cmd
    for cmd in openssl awk grep sed date mktemp install; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            log_error "Required command '$cmd' is not installed or not in PATH."
            exit 2
        fi
    done
    [[ $# -ge 1 ]] || usage

    WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/pki-crl.XXXXXX")" || {
        log_error "Unable to create a temporary working directory"; exit 2; }

    local sub="$1"; shift
    case "$sub" in
        gen)        cmd_gen "$@" ;;
        gen-subcas) cmd_gen_subcas "$@" ;;
        revoke)     cmd_revoke "$@" ;;
        check)      cmd_check "$@" ;;
        *)          usage ;;
    esac
}

main "$@"
