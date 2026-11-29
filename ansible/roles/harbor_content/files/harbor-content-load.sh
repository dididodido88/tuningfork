#!/bin/bash
# harbor-content-load: push the images of one image archive into Harbor.
#
# The archive is a `docker save` tar.gz, as rancher-save-images.sh makes, or RKE2's
# rke2-images.linux-amd64.tar.gz. The list holds one image per line. Images are named as
# rancher-load-images.sh (Rancher v2.15.3) names them:
#   <registry>/<path>/<line>          if the line contains a '/'
#   <registry>/<path>/rancher/<line>  otherwise
# --strip removes a prefix (such as docker.io/) from the line for the target name only; the
# source tag stays the line as written.
#
# Unlike rancher-load-images.sh it skips what Harbor already has, stops on the first error, and
# removes what it added to the local image store.
#
# Installed by roles/harbor_content, which runs it:
#   harbor-content-load missing --list F --registry HOST [--path P] [--strip S] --auth CURLCFG
#   harbor-content-load load    --list F --registry HOST [--path P] [--strip S] --auth CURLCFG --archive F
#
# missing  prints "missing <source> <target>" for each image Harbor lacks.
# load     runs docker load, then tags and pushes each missing image (Docker must already be
#          logged in, through DOCKER_CONFIG), then removes the tags it made and the images it
#          loaded, except images that were there before.
# Both end with one line: "summary total=<n> missing=<n> pushed=<n>".
#
# --auth is a curl config file with the Harbor API login, e.g.
#   header = "Authorization: Basic <base64 of admin:password>"
# It is read for each API call and never printed.
set -euo pipefail
umask 077

die() { echo "harbor-content-load: $*" >&2; exit 1; }

cmd="${1:-}"
[[ $# -gt 0 ]] && shift
list="" registry="" rpath="" strip="" auth="" archive=""
while [[ $# -gt 0 ]]; do
    [[ $# -ge 2 ]] || die "option $1 needs a value"
    case "$1" in
        --list)     list="$2" ;;
        --registry) registry="$2" ;;
        --path)     rpath="$2" ;;
        --strip)    strip="$2" ;;
        --auth)     auth="$2" ;;
        --archive)  archive="$2" ;;
        *)          die "unknown option: $1" ;;
    esac
    shift 2
done

case "$cmd" in
    missing|load) ;;
    *) die "usage: harbor-content-load missing|load --list F --registry HOST [--path P] [--strip S] --auth F [--archive F]" ;;
esac
[[ -r "$list" ]] || die "list not readable: ${list:-<unset>}"
[[ -r "$auth" ]] || die "auth file not readable: ${auth:-<unset>}"
[[ "$registry" =~ ^[A-Za-z0-9.-]+(:[0-9]+)?$ ]] || die "bad --registry: ${registry:-<unset>}"
rpath="${rpath#/}"; rpath="${rpath%/}"
[[ -z "$rpath" || "$rpath" =~ ^[a-z0-9]+([._/-][a-z0-9]+)*$ ]] || die "bad --path: $rpath"
if [[ "$cmd" == load ]]; then
    [[ -r "$archive" ]] || die "archive not readable: ${archive:-<unset>}"
fi

name_re='^[a-z0-9]+([._-]+[a-z0-9]+)*(/[a-z0-9]+([._-]+[a-z0-9]+)*)+$'
tag_re='^[A-Za-z0-9_][A-Za-z0-9._-]{0,127}$'

# ---- Read the list ------------------------------------------------------------------------------
SRC=(); TGT=(); PROJ=(); REPO=(); TAG=()
lineno=0
while IFS= read -r line || [[ -n "$line" ]]; do
    lineno=$((lineno + 1))
    line="${line%$'\r'}"
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [[ -z "$line" || "$line" == \#* ]] && continue
    [[ "$line" == *@* ]] && die "line ${lineno} (${line}): digest references aren't supported; use a tag"
    [[ "$line" == *rancher/charts/* ]] && die "line ${lineno} (${line}): OCI chart lines aren't supported; push charts with harbor_content_charts"

    rest="$line"
    if [[ -n "$strip" && "$rest" == "$strip"* ]]; then rest="${rest#"$strip"}"; fi
    if [[ "$rest" == */* ]]; then path="$rest"; else path="rancher/$rest"; fi
    [[ -n "$rpath" ]] && path="${rpath}/${path}"

    last="${path##*/}"
    if [[ "$last" == *:* ]]; then
        tag="${last##*:}"; name="${path%:*}"
    else
        tag="latest"; name="$path"
    fi
    [[ "$name" =~ $name_re ]] || die "line ${lineno} (${line}): target ${name} isn't a valid <project>/<repository>"
    [[ "$tag" =~ $tag_re ]] || die "line ${lineno} (${line}): bad tag ${tag}"

    SRC+=("$line")
    TGT+=("${registry}/${name}:${tag}")
    PROJ+=("${name%%/*}")
    REPO+=("${name#*/}")
    TAG+=("$tag")
done < "$list"
total=${#SRC[@]}
(( total > 0 )) || die "no images in ${list}"

# ---- Harbor API ---------------------------------------------------------------------------------
api="https://${registry}/api/v2.0"

http_status() {  # http_status URL [curl args...] -> HTTP status code
    local url="$1"; shift
    curl -sS -o /dev/null -w '%{http_code}' --max-time 60 -K "$auth" "$@" "$url" \
        || die "request failed: ${url}"
}

declare -A PROJECT_OK=()
for p in "${PROJ[@]}"; do
    [[ -n "${PROJECT_OK[$p]:-}" ]] && continue
    code="$(http_status "${api}/projects/${p}" -H 'X-Is-Resource-Name: true')"
    case "$code" in
        200) PROJECT_OK[$p]=1 ;;
        404) die "Harbor has no project '${p}' (needed by the list ${list}); add it to harbor_projects (roles/harbor)" ;;
        *)   die "HTTP ${code} looking up project '${p}'" ;;
    esac
done

MISSING=()
for ((i = 0; i < total; i++)); do
    repo_enc="${REPO[i]//\//%252F}"
    code="$(http_status "${api}/projects/${PROJ[i]}/repositories/${repo_enc}/artifacts/${TAG[i]}")"
    case "$code" in
        200) ;;
        404) MISSING+=("$i") ;;
        *)   die "HTTP ${code} checking ${TGT[i]}" ;;
    esac
done

summary() { echo "summary total=${total} missing=${#MISSING[@]} pushed=${1}"; }

if [[ "$cmd" == missing ]]; then
    for i in "${MISSING[@]+"${MISSING[@]}"}"; do
        echo "missing ${SRC[i]} ${TGT[i]}"
    done
    summary 0
    exit 0
fi

# ---- Load, tag, push, clean up ------------------------------------------------------------------
if (( ${#MISSING[@]} == 0 )); then
    summary 0
    exit 0
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/harbor-content.XXXXXX")"
CREATED=()
cleanup() {
    local t n id
    for t in "${CREATED[@]+"${CREATED[@]}"}"; do
        docker rmi "$t" >/dev/null 2>&1 || true
    done
    if [[ -s "$work/loaded" ]]; then
        while IFS= read -r n; do
            id="$(docker image inspect --format '{{.Id}}' "$n" 2>/dev/null)" || continue
            grep -qxF "$id" "$work/before" || docker rmi "$n" >/dev/null 2>&1 || true
        done < "$work/loaded"
    fi
    rm -rf "$work"
}
trap cleanup EXIT

docker image ls -aq --no-trunc | sort -u > "$work/before"
echo "Loading ${archive} ..." >&2
docker load --input "$archive" > "$work/load.out"
sed -n 's/^Loaded image: //p' "$work/load.out" > "$work/loaded"
echo "Loaded $(wc -l < "$work/loaded") image(s)" >&2

pushed=0
for i in "${MISSING[@]}"; do
    docker image inspect "${SRC[i]}" >/dev/null 2>&1 \
        || die "${SRC[i]} is in the list but not in ${archive}"
    docker tag "${SRC[i]}" "${TGT[i]}"
    CREATED+=("${TGT[i]}")
    echo "Pushing ${TGT[i]}" >&2
    docker push "${TGT[i]}" >&2
    pushed=$((pushed + 1))
done
summary "$pushed"
