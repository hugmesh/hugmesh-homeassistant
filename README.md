# hugmesh-homeassistant

Home Assistant Core with single sign-on, as a container image: the upstream image
(pinned by digest, never rebuilt or patched) plus the
[hass-oidc-auth](https://github.com/christiaangoossens/hass-oidc-auth) component
(pinned by checksum) and a start-up step that turns `HUGMESH_HA_*` settings into
Home Assistant configuration. Image: `ghcr.io/hugmesh/hugmesh-homeassistant`
(amd64 and arm64; tags `:beta`, `:X.Y.Z`, `:sha-<12>`). Signed (cosign) and attested.

## Run it

    cd compose && cp .env.example .env && docker compose up -d     # http://localhost:8123

Tor-only (nothing published, no internet for Home Assistant, single sign-on off):

    cd compose && docker compose -f docker-compose.onion.yml up -d && ./onion-address.sh

Back up the `tor-private` volume: it is the onion address.

## Single sign-on

Sign-in page: `/auth/oidc/welcome`. Register Home Assistant with your identity provider
with the callback `<your HA URL>/auth/oidc/callback`. If the provider is down, sign in
with a local account (the component documents a `skip_oidc_redirect` backup login).

Every variable is optional; `*_FILE` reads the value from a file (use it for secrets).

| Variable | Meaning |
| --- | --- |
| `HUGMESH_HA_SSO_MODE` | `none` (default), `casdoor` (HugMesh preset) or `oidc` (any OpenID Connect provider) |
| `HUGMESH_HA_CASDOOR_URL` | casdoor: base URL; discovery becomes `<url>/.well-known/openid-configuration` |
| `HUGMESH_HA_OIDC_DISCOVERY_URL` | oidc: the discovery document (required) |
| `HUGMESH_HA_OIDC_CLIENT_ID` | client id (required when SSO is on) |
| `HUGMESH_HA_OIDC_CLIENT_SECRET` | optional; omit for a public client with PKCE |
| `HUGMESH_HA_OIDC_DISPLAY_NAME` | name on the sign-in button |
| `HUGMESH_HA_OIDC_ID_TOKEN_SIGNING_ALG` | e.g. `RS256` (`none` is refused) |
| `HUGMESH_HA_OIDC_GROUPS_SCOPE`, `_ADDITIONAL_SCOPES` | scope carrying groups; extra scopes, comma separated |
| `HUGMESH_HA_OIDC_CLAIM_USERNAME`, `_CLAIM_DISPLAY_NAME`, `_CLAIM_GROUPS` | claim names |
| `HUGMESH_HA_OIDC_ROLE_ADMIN`, `_ROLE_USER`, `_ROLE_READ_ONLY` | group names mapped to Home Assistant roles. With a user role set, people in none of the groups are rejected |
| `HUGMESH_HA_OIDC_AUTOMATIC_USER_LINKING`, `_REQUIRE_EXISTING_USER`, `_AUTOMATIC_PERSON_CREATION` | account linking behaviour (booleans). Automatic linking trusts the provider's username: a warning is logged |
| `HUGMESH_HA_OIDC_DISABLE_PKCE`, `_INCLUDE_GROUPS_SCOPE`, `_FORCE_HTTPS`, `_DEFAULT_REDIRECT` | booleans passed to the component |
| `HUGMESH_HA_OIDC_TLS_VERIFY`, `HUGMESH_HA_OIDC_TLS_CA_FILE` | provider TLS checking; a CA bundle path |
| `HUGMESH_HA_TRUSTED_PROXIES` | CIDRs of a reverse proxy; sets `use_x_forwarded_for` |

The `casdoor` preset maps the `roles` claim: `ROLE_HOME_MANAGER` is admin, `ROLE_HOME`
is user, `ROLE_HOME_KIOSK` is read-only. Bad settings stop the container with a message
naming the variable; SSO is never silently turned off. The generated files live in
`/config/hugmesh/` and a marked block in `configuration.yaml`; your own settings are kept,
and a hand-written `auth_oidc:` section together with SSO mode on is refused.

**Not covered yet:** the casdoor role and claim names are tested against a stub provider,
not a live Casdoor. There is no option to disable local login.

## Tests

    bash tests/test-render-config.sh [image]   # every option and refusal, fast
    bash smoke-test.sh [image]                 # real boot against a stub provider
    bash check-pins.sh                         # pins still match upstream

Licence: Apache-2.0 (this repository). Home Assistant is Apache-2.0, hass-oidc-auth is MIT.
