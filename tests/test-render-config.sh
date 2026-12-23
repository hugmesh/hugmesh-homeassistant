#!/usr/bin/env bash
# Runs the start-up renderer inside the built image against a throwaway /config, once per
# case, and checks the generated files. Fast (no Home Assistant boot).
#   bash tests/test-render-config.sh [image]    default: hugmesh-homeassistant:dev
set -uo pipefail
IMG="${1:-hugmesh-homeassistant:dev}"
pass=0; fail=0
ok()  { echo "  PASS $*"; pass=$((pass+1)); }
bad() { echo "  FAIL $*"; fail=$((fail+1)); }

W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
mkdir -p "$W/ca"; : > "$W/ca/ca.pem"; printf 'sekret-from-file\n' > "$W/ca/secret"

# run NAME [docker -e args...]  -> $W/NAME/{out,rc,config/...}
run() {
  local name="$1"; shift
  mkdir -p "$W/$name/config"
  docker run --rm --user "$(id -u):$(id -g)" --entrypoint python3 -v "$W/$name/config:/config" -v "$W/ca:/ca:ro" "$@" \
    "$IMG" /usr/local/share/hugmesh/render-config.py >"$W/$name/out" 2>&1
  echo $? >"$W/$name/rc"
}
has()  { grep -qF -- "$2" "$W/$1"; }
rc()   { cat "$W/$1/rc"; }

echo "== renderer: every sign-on option =="

run none
[ "$(rc none)" = 0 ] && ok "default (none): starts" || bad "default (none): rc $(rc none)"
[ ! -e "$W/none/config/hugmesh/auth_oidc.yaml" ] && ok "none: no auth_oidc file" || bad "none: wrote auth_oidc.yaml"
has none/config/configuration.yaml "default_config:" && ok "none: fresh configuration.yaml has default_config" || bad "none: no default_config"
! has none/config/configuration.yaml "auth_oidc" && ok "none: configuration.yaml does not mention auth_oidc" || bad "none: configuration.yaml mentions auth_oidc"
[ -f "$W/none/config/custom_components/auth_oidc/manifest.json" ] && ok "none: component installed (UI configuration stays possible)" || bad "none: component missing"
[ -f "$W/none/config/custom_components/auth_oidc/static/style.css" ] && ok "component ships its stylesheet" || bad "component stylesheet missing"

run casdoor -e HUGMESH_HA_SSO_MODE=casdoor -e HUGMESH_HA_CASDOOR_URL=https://id.example.net/ -e HUGMESH_HA_OIDC_CLIENT_ID=home
F=casdoor/config/hugmesh/auth_oidc.yaml
[ "$(rc casdoor)" = 0 ] && ok "casdoor: starts" || bad "casdoor: rc $(rc casdoor): $(cat "$W/casdoor/out")"
has $F 'discovery_url: "https://id.example.net/.well-known/openid-configuration"' && ok "casdoor: discovery URL derived (trailing slash trimmed)" || bad "casdoor: discovery URL"
has $F 'groups: "roles"' && has $F 'admin: "ROLE_HOME_MANAGER"' && has $F 'user: "ROLE_HOME"' && has $F 'read_only: "ROLE_HOME_KIOSK"' && ok "casdoor: roles claim + the three home roles mapped" || bad "casdoor: role mapping"
has casdoor/config/configuration.yaml 'auth_oidc: !include hugmesh/auth_oidc.yaml' && ok "casdoor: configuration.yaml includes it" || bad "casdoor: include missing"

run oidcfull -e HUGMESH_HA_SSO_MODE=oidc \
  -e HUGMESH_HA_OIDC_DISCOVERY_URL=https://idp.example.org/.well-known/openid-configuration \
  -e HUGMESH_HA_OIDC_CLIENT_ID=ha -e HUGMESH_HA_OIDC_CLIENT_SECRET_FILE=/ca/secret \
  -e 'HUGMESH_HA_OIDC_DISPLAY_NAME=Example SSO' -e HUGMESH_HA_OIDC_ID_TOKEN_SIGNING_ALG=ES256 \
  -e HUGMESH_HA_OIDC_GROUPS_SCOPE=memberof -e 'HUGMESH_HA_OIDC_ADDITIONAL_SCOPES=email, offline' \
  -e HUGMESH_HA_OIDC_CLAIM_USERNAME=upn -e HUGMESH_HA_OIDC_CLAIM_DISPLAY_NAME=cn -e HUGMESH_HA_OIDC_CLAIM_GROUPS=memberof \
  -e HUGMESH_HA_OIDC_ROLE_ADMIN=ha-admins -e HUGMESH_HA_OIDC_ROLE_USER=ha-users -e HUGMESH_HA_OIDC_ROLE_READ_ONLY=ha-view \
  -e HUGMESH_HA_OIDC_AUTOMATIC_USER_LINKING=true -e HUGMESH_HA_OIDC_REQUIRE_EXISTING_USER=true \
  -e HUGMESH_HA_OIDC_AUTOMATIC_PERSON_CREATION=false -e HUGMESH_HA_OIDC_DISABLE_PKCE=true \
  -e HUGMESH_HA_OIDC_INCLUDE_GROUPS_SCOPE=false -e HUGMESH_HA_OIDC_FORCE_HTTPS=true -e HUGMESH_HA_OIDC_DEFAULT_REDIRECT=true \
  -e HUGMESH_HA_OIDC_TLS_VERIFY=false -e HUGMESH_HA_OIDC_TLS_CA_FILE=/ca/ca.pem \
  -e HUGMESH_HA_TRUSTED_PROXIES=10.0.0.0/8,fd00::/8
F=oidcfull/config/hugmesh/auth_oidc.yaml
[ "$(rc oidcfull)" = 0 ] && ok "oidc (all options): starts" || bad "oidc (all options): rc $(rc oidcfull): $(cat "$W/oidcfull/out")"
for want in 'client_id: "ha"' 'client_secret: "sekret-from-file"' 'display_name: "Example SSO"' 'id_token_signing_alg: "ES256"' \
            'groups_scope: "memberof"' '- "email"' '- "offline"' 'username: "upn"' 'display_name: "cn"' 'groups: "memberof"' \
            'admin: "ha-admins"' 'user: "ha-users"' 'read_only: "ha-view"' 'automatic_user_linking: true' 'require_existing_user: true' \
            'automatic_person_creation: false' 'disable_rfc7636: true' 'include_groups_scope: false' 'force_https: true' \
            'default_redirect: true' 'tls_verify: false' 'tls_ca_path: "/ca/ca.pem"'; do
  has $F "$want" && ok "oidc: $want" || bad "oidc: missing $want"
done
has oidcfull/out "automatic_user_linking is on" && ok "oidc: warns about automatic user linking" || bad "oidc: no linking warning"
has oidcfull/out "TLS verification" && ok "oidc: warns about disabled TLS verification" || bad "oidc: no TLS warning"
has oidcfull/config/hugmesh/http.yaml 'use_x_forwarded_for: true' && has oidcfull/config/hugmesh/http.yaml '- "10.0.0.0/8"' && has oidcfull/config/hugmesh/http.yaml '- "fd00::/8"' && ok "trusted proxies rendered" || bad "trusted proxies"
has oidcfull/config/configuration.yaml 'http: !include hugmesh/http.yaml' && ok "configuration.yaml includes http" || bad "http include"
[ "$(stat -c %a "$W/oidcfull/config/hugmesh/auth_oidc.yaml")" = 600 ] && ok "generated file holding the secret is 0600" || bad "mode of auth_oidc.yaml"

echo "== renderer: it refuses, rather than silently turning SSO off =="
run bad1 -e HUGMESH_HA_SSO_MODE=saml
[ "$(rc bad1)" != 0 ] && has bad1/out HUGMESH_HA_SSO_MODE && ok "unknown mode refused, names the variable" || bad "unknown mode accepted"
run bad2 -e HUGMESH_HA_SSO_MODE=oidc -e HUGMESH_HA_OIDC_DISCOVERY_URL=https://x/.well-known/openid-configuration
[ "$(rc bad2)" != 0 ] && has bad2/out OIDC_CLIENT_ID && ok "missing client id refused" || bad "missing client id accepted"
run bad3 -e HUGMESH_HA_SSO_MODE=oidc -e HUGMESH_HA_OIDC_CLIENT_ID=ha
[ "$(rc bad3)" != 0 ] && has bad3/out OIDC_DISCOVERY_URL && ok "oidc without a discovery URL refused" || bad "oidc without discovery accepted"
run bad4 -e HUGMESH_HA_SSO_MODE=casdoor -e HUGMESH_HA_OIDC_CLIENT_ID=ha
[ "$(rc bad4)" != 0 ] && has bad4/out CASDOOR_URL && ok "casdoor without its URL refused" || bad "casdoor without URL accepted"
run bad5 -e HUGMESH_HA_SSO_MODE=oidc -e HUGMESH_HA_OIDC_CLIENT_ID=ha -e HUGMESH_HA_OIDC_DISCOVERY_URL=ftp://x -e HUGMESH_HA_OIDC_FORCE_HTTPS=maybe
[ "$(rc bad5)" != 0 ] && ok "non-http URL / non-boolean refused" || bad "bad values accepted"
run bad6 -e HUGMESH_HA_SSO_MODE=oidc -e HUGMESH_HA_OIDC_CLIENT_ID=ha -e HUGMESH_HA_OIDC_DISCOVERY_URL=https://x/ -e HUGMESH_HA_OIDC_ID_TOKEN_SIGNING_ALG=none
[ "$(rc bad6)" != 0 ] && has bad6/out SIGNING_ALG && ok "alg none refused" || bad "alg none accepted"
run bad7 -e HUGMESH_HA_TRUSTED_PROXIES='10.0.0.0/8, evil;rm'
[ "$(rc bad7)" != 0 ] && ok "malformed trusted proxy refused" || bad "malformed proxy accepted"
run bad8 -e HUGMESH_HA_SSO_MODE=oidc -e HUGMESH_HA_OIDC_CLIENT_ID=ha -e HUGMESH_HA_OIDC_DISCOVERY_URL=https://x/ -e HUGMESH_HA_OIDC_TLS_CA_FILE=/nonexistent
[ "$(rc bad8)" != 0 ] && ok "missing CA file refused" || bad "missing CA file accepted"

echo "== renderer: it leaves the operator's own configuration alone =="
mkdir -p "$W/keep/config"; printf 'default_config:\nhomeassistant:\n  name: Keep me\nhttp:\n  server_port: 8123\n' > "$W/keep/config/configuration.yaml"
docker run --rm --user "$(id -u):$(id -g)" --entrypoint python3 -v "$W/keep/config:/config" -e HUGMESH_HA_SSO_MODE=oidc -e HUGMESH_HA_OIDC_CLIENT_ID=ha \
  -e HUGMESH_HA_OIDC_DISCOVERY_URL=https://x/ -e HUGMESH_HA_TRUSTED_PROXIES=10.0.0.0/8 "$IMG" /usr/local/share/hugmesh/render-config.py >"$W/keep/out" 2>&1
has keep/config/configuration.yaml 'name: Keep me' && has keep/config/configuration.yaml 'server_port: 8123' && ok "existing settings kept" || bad "existing settings lost"
has keep/out "already has its own \`http:\`" && ! has keep/config/configuration.yaml 'http: !include' && ok "existing http: section kept, and the operator is told the proxies were not applied" || bad "http conflict handling"
# a second start is idempotent and switching SSO off removes the managed pieces
cp "$W/keep/config/configuration.yaml" "$W/keep/first"
docker run --rm --user "$(id -u):$(id -g)" --entrypoint python3 -v "$W/keep/config:/config" -e HUGMESH_HA_SSO_MODE=oidc -e HUGMESH_HA_OIDC_CLIENT_ID=ha \
  -e HUGMESH_HA_OIDC_DISCOVERY_URL=https://x/ -e HUGMESH_HA_TRUSTED_PROXIES=10.0.0.0/8 "$IMG" /usr/local/share/hugmesh/render-config.py >/dev/null 2>&1
cmp -s "$W/keep/first" "$W/keep/config/configuration.yaml" && ok "a second start changes nothing (idempotent)" || bad "second start changed configuration.yaml"
docker run --rm --user "$(id -u):$(id -g)" --entrypoint python3 -v "$W/keep/config:/config" "$IMG" /usr/local/share/hugmesh/render-config.py >/dev/null 2>&1
! has keep/config/configuration.yaml 'auth_oidc' && [ ! -e "$W/keep/config/hugmesh/auth_oidc.yaml" ] && has keep/config/configuration.yaml 'name: Keep me' && ok "SSO off again: managed pieces removed, operator settings intact" || bad "turning SSO off left residue"
mkdir -p "$W/own/config"; printf 'default_config:\nauth_oidc:\n  client_id: x\n  discovery_url: https://x/\n' > "$W/own/config/configuration.yaml"
docker run --rm --user "$(id -u):$(id -g)" --entrypoint python3 -v "$W/own/config:/config" -e HUGMESH_HA_SSO_MODE=oidc -e HUGMESH_HA_OIDC_CLIENT_ID=ha -e HUGMESH_HA_OIDC_DISCOVERY_URL=https://x/ "$IMG" /usr/local/share/hugmesh/render-config.py >"$W/own/out" 2>&1
[ $? != 0 ] && has own/out "one source of truth" && ok "own auth_oidc: section plus managed SSO refused (one source of truth)" || bad "double auth_oidc accepted"

echo "== renderer: ${pass} passed, ${fail} failed =="
[ "$fail" = 0 ]
