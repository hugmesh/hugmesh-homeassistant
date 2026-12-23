#!/usr/bin/env bash
# Boots the real image and proves the sign-in path, against a stub identity provider.
#   bash smoke-test.sh [image]        default: hugmesh-homeassistant:dev
# Needs docker. Takes a few minutes: Home Assistant boots three times.
#   1. SSO off: Home Assistant answers and the sign-on pages are not there.
#   2. HugMesh (casdoor) preset: the sign-in redirect names our client, PKCE (S256), a nonce, the
#      callback on THIS host, and asks for the groups scope.
#   3. Generic OIDC with non-default options: extra scope requested, groups scope dropped.
# Config lives in a docker volume per boot (removed with `docker volume rm`), so nothing is
# left root-owned on the host.
set -uo pipefail
IMG="${1:-hugmesh-homeassistant:dev}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TAG="hugha-smoke-$$"
NET="${TAG}-net"
pass=0; fail=0
ok()  { echo "  PASS $*"; pass=$((pass+1)); }
bad() { echo "  FAIL $*"; fail=$((fail+1)); }

JAR="$(mktemp)"
VOLS=()
cleanup() {
  docker rm -f "${TAG}-idp" "${TAG}-ha" >/dev/null 2>&1
  docker network rm "$NET" >/dev/null 2>&1
  local v; for v in "${VOLS[@]:-}"; do [ -n "$v" ] && docker volume rm "$v" >/dev/null 2>&1; done
  rm -f "$JAR"
}
trap cleanup EXIT

docker network create "$NET" >/dev/null || { echo "cannot create a docker network"; exit 1; }
docker run -d --rm --name "${TAG}-idp" --network "$NET" -v "$HERE/tests/stub_idp.py:/s.py:ro" \
  python:3.13-alpine python3 /s.py "http://${TAG}-idp:8080" 8080 >/dev/null || { echo "cannot start the stub identity provider"; exit 1; }

PORT="$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])')"
BASE="http://127.0.0.1:${PORT}"
N=0

# start [-e ...]: a fresh config volume, boot, wait for the HTTP server
start() {
  docker rm -f "${TAG}-ha" >/dev/null 2>&1
  N=$((N+1)); local vol="${TAG}-cfg${N}"; docker volume create "$vol" >/dev/null; VOLS+=("$vol")
  docker run -d --name "${TAG}-ha" --network "$NET" -p "127.0.0.1:${PORT}:8123" -v "$vol:/config" "$@" "$IMG" >/dev/null || return 1
  local i
  for i in $(seq 1 90); do
    [ "$(curl -s -o /dev/null -w '%{http_code}' "$BASE/" 2>/dev/null)" != 000 ] && return 0
    docker inspect -f '{{.State.Running}}' "${TAG}-ha" 2>/dev/null | grep -q true || return 1
    sleep 3
  done
  return 1
}
# Home Assistant's HTTP server answers before integrations have registered their pages
wait_welcome() {
  local i
  for i in $(seq 1 60); do
    [ "$(curl -s -o /dev/null -w '%{http_code}' "$BASE/auth/oidc/welcome" 2>/dev/null)" = 200 ] && return 0
    sleep 3
  done
  return 1
}
# the authorization URL the sign-in redirect points at (decoded), using the state cookie
auth_url() {
  : > "$JAR"
  curl -s -c "$JAR" -o /dev/null "$BASE/auth/oidc/welcome"
  curl -s -b "$JAR" "$BASE/auth/oidc/redirect" | python3 -c '
import re, sys, urllib.parse
t = sys.stdin.read()
m = re.search(r"(http[^\"\x27 <]*authorize[^\"\x27 <]*)", t)
print(urllib.parse.unquote(m.group(1)) if m else "")'
}

echo "== smoke: 1. SSO off =="
if start; then
  ok "boots with no SSO settings"
  sleep 20   # let integrations register their pages before asserting one is absent
  [ "$(curl -s -o /dev/null -w '%{http_code}' "$BASE/auth/oidc/welcome")" = 404 ] && ok "sign-on pages are not served" || bad "welcome page exists with SSO off"
else bad "did not boot"; docker logs "${TAG}-ha" 2>&1 | tail -15; fi

echo "== smoke: 2. HugMesh identity provider preset =="
if start -e HUGMESH_HA_SSO_MODE=casdoor -e "HUGMESH_HA_CASDOOR_URL=http://${TAG}-idp:8080" -e HUGMESH_HA_OIDC_CLIENT_ID=hugmesh-home; then
  ok "boots with the casdoor preset"
  wait_welcome || bad "the welcome page never appeared"
  [ "$(curl -s -o /dev/null -w '%{http_code}' "$BASE/auth/oidc/welcome")" = 200 ] && ok "welcome page is served" || bad "no welcome page"
  U="$(auth_url)"
  case "$U" in "http://${TAG}-idp:8080/login/oauth/authorize?"*) ok "redirects to the provider's authorization endpoint (found through discovery)";; *) bad "redirect target: ${U:-none}";; esac
  for want in "client_id=hugmesh-home" "code_challenge_method=S256" "code_challenge=" "nonce=" "state=" "response_type=code" \
              "redirect_uri=http%3A%2F%2F127.0.0.1%3A${PORT}%2Fauth%2Foidc%2Fcallback" "scope=openid+profile+groups"; do
    case "$U" in *"$want"*) ok "authorization URL has $want";; *) bad "authorization URL lacks $want";; esac
  done
  if docker logs "${TAG}-ha" 2>&1 | grep -qiE "custom_components.auth_oidc.*(ERROR|Exception)|Traceback"; then
    bad "component logged an error"; docker logs "${TAG}-ha" 2>&1 | grep -iE "auth_oidc|Traceback" | head -5
  else ok "no component error in the log"; fi
  if docker logs "${TAG}-ha" 2>&1 | grep -q "style.css' is missing"; then bad "sign-in pages are missing their stylesheet"; else ok "sign-in pages have their stylesheet"; fi
else bad "did not boot"; docker logs "${TAG}-ha" 2>&1 | tail -15; fi

echo "== smoke: 3. generic OIDC, non-default options =="
if start -e HUGMESH_HA_SSO_MODE=oidc -e "HUGMESH_HA_OIDC_DISCOVERY_URL=http://${TAG}-idp:8080/.well-known/openid-configuration" \
         -e HUGMESH_HA_OIDC_CLIENT_ID=ha-generic -e HUGMESH_HA_OIDC_ADDITIONAL_SCOPES=email -e HUGMESH_HA_OIDC_INCLUDE_GROUPS_SCOPE=false \
         -e HUGMESH_HA_OIDC_DISPLAY_NAME=Example; then
  wait_welcome || bad "the welcome page never appeared"
  U="$(auth_url)"
  case "$U" in *"client_id=ha-generic"*) ok "client id from the environment";; *) bad "client id: ${U:-none}";; esac
  case "$U" in *"scope=openid+profile+email"*) ok "extra scope requested";; *) bad "scope: ${U:-none}";; esac
  case "$U" in *groups*) bad "groups scope still requested";; *) ok "groups scope dropped";; esac
  curl -s "$BASE/auth/oidc/welcome" | grep -q "Example" && ok "welcome page uses the display name" || bad "display name not shown"
else bad "did not boot"; docker logs "${TAG}-ha" 2>&1 | tail -15; fi

echo "== smoke: ${pass} passed, ${fail} failed =="
[ "$fail" = 0 ]
