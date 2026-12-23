#!/usr/bin/env bash
# Checks the pins in the Dockerfile are well formed and, with network access, still true:
#   * HA_DIGEST is the index digest the registry serves for the Home Assistant tag HA_VERSION
#     (a moved tag is a question for a human, never something to build past);
#   * OIDC_SHA256 is the sha256 of the sign-on component's release zip for OIDC_VERSION.
# Fails closed: when it cannot ask, it refuses rather than guessing.
#   bash check-pins.sh [Dockerfile]            well-formed + live checks
#   OFFLINE=1 bash check-pins.sh [Dockerfile]  well-formed only
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
dockerfile="${1:-$here/Dockerfile}"
arg() { sed -n "s/^ARG $1=//p" "$dockerfile" | sort -u; }
one() { local v; v="$(arg "$1")"; [ "$(printf '%s\n' "$v" | grep -c .)" = 1 ] || { echo "::error::$dockerfile gives ARG $1 $(printf '%s\n' "$v" | grep -c .) different defaults" >&2; exit 1; }; printf '%s' "$v"; }

ha_version="$(one HA_VERSION)"; ha_digest="$(one HA_DIGEST)"
oidc_version="$(one OIDC_VERSION)"; oidc_sha="$(one OIDC_SHA256)"
[[ "$ha_version" =~ ^[0-9]{4}\.[0-9]+\.[0-9]+$ ]] || { echo "::error::HA_VERSION '$ha_version' is not YYYY.M.P" >&2; exit 1; }
[[ "$oidc_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "::error::OIDC_VERSION '$oidc_version' is not MAJOR.MINOR.PATCH" >&2; exit 1; }
[[ "$ha_digest" =~ ^sha256:[0-9a-f]{64}$ ]] || { echo "::error::HA_DIGEST '$ha_digest' is not sha256:<64 hex>" >&2; exit 1; }
[[ "$oidc_sha" =~ ^[0-9a-f]{64}$ ]] || { echo "::error::OIDC_SHA256 '$oidc_sha' is not 64 hex" >&2; exit 1; }
echo "pins well formed: Home Assistant $ha_version, auth_oidc $oidc_version"
[ "${OFFLINE:-0}" = 1 ] && exit 0

rc=0
served="$(docker buildx imagetools inspect "ghcr.io/home-assistant/home-assistant:$ha_version" 2>&1 | sed -n 's/^Digest:[[:space:]]*//p' | head -n 1)" || rc=$?
if [ "$rc" != 0 ] || [ -z "$served" ]; then
  echo "::error::could not read the digest of home-assistant:$ha_version; refusing to guess" >&2; exit 1
fi
if [ "$served" != "$ha_digest" ]; then
  echo "::error::upstream home-assistant:$ha_version is now $served, not the pinned HA_DIGEST $ha_digest. Upstream moved its tag: find out why before building anything from it." >&2
  exit 1
fi
echo "home-assistant:$ha_version -> $ha_digest (pinned digest)"

url="https://github.com/christiaangoossens/hass-oidc-auth/releases/download/v$oidc_version/hass-oidc-auth.zip"
got="$(curl -fsSL --retry 5 --retry-delay 5 "$url" | sha256sum | cut -d' ' -f1)" || { echo "::error::could not download $url" >&2; exit 1; }
if [ "$got" != "$oidc_sha" ]; then
  echo "::error::auth_oidc v$oidc_version zip is now sha256 $got, not the pinned OIDC_SHA256 $oidc_sha" >&2; exit 1
fi
echo "auth_oidc v$oidc_version -> $oidc_sha (pinned checksum)"
