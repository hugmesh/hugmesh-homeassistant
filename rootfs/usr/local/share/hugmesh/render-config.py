#!/usr/bin/env python3
"""Render HugMesh's Home Assistant settings from the environment, before HA starts.

Run by /etc/cont-init.d/50-hugmesh.sh on every start. It owns exactly two things under
/config and leaves the rest of the operator's configuration alone:

  * /config/hugmesh/*.yaml          generated files (rewritten each start)
  * a marked block in configuration.yaml that !includes them

Single sign-on is configured through the auth_oidc custom component baked into this
image (christiaangoossens/hass-oidc-auth, pinned by commit in the Dockerfile). Every
setting that component documents is reachable here as HUGMESH_HA_* (see README.md).

Fail closed: a requested sign-on mode that is incomplete or misspelled stops the container
with an error that names the variable. It never falls back to "no SSO" silently, because
that would leave an operator believing single sign-on protects a door it does not.

Standard library only (the Home Assistant image's Python has no YAML writer that is safe to
rely on from here, and JSON scalars are valid YAML).
"""
from __future__ import annotations

import json
import os
import re
import shutil
import sys
from pathlib import Path

PFX = "HUGMESH_HA_"
CONFIG = Path(os.environ.get("HUGMESH_HA_CONFIG_DIR", "/config"))
SHARE = Path(os.environ.get("HUGMESH_HA_SHARE_DIR", "/usr/local/share/hugmesh"))
BEGIN = "# BEGIN hugmesh (managed; edits between the markers are overwritten at every start)"
END = "# END hugmesh"

MODES = ("none", "casdoor", "oidc")
ALGS = ("RS256", "RS384", "RS512", "ES256", "ES384", "ES512", "PS256", "PS384", "PS512",
        "HS256", "HS384", "HS512", "EdDSA")

# What the HugMesh identity provider (Casdoor) puts in a token, and how the home roles map
# onto Home Assistant's three groups. Casdoor's discovery document lives at the server
# root; every value is overridable because a mesh may front it differently.
CASDOOR_DEFAULTS = {
    "claim_username": "preferred_username",
    "claim_display_name": "name",
    "claim_groups": "roles",
    "role_admin": "ROLE_HOME_MANAGER",
    "role_user": "ROLE_HOME",
    "role_read_only": "ROLE_HOME_KIOSK",
    "alg": "RS256",
    "display_name": "HugMesh",
}


class ConfigError(Exception):
    pass


def env(name: str, default: str | None = None) -> str | None:
    """HUGMESH_HA_<name>, or HUGMESH_HA_<name>_FILE (a secret mounted as a file)."""
    file_var = os.environ.get(f"{PFX}{name}_FILE")
    if file_var:
        p = Path(file_var)
        if not p.is_file():
            raise ConfigError(f"{PFX}{name}_FILE points at {file_var}, which is not a file")
        return p.read_text(encoding="utf-8").strip()
    v = os.environ.get(f"{PFX}{name}")
    if v is None or v == "":
        return default
    return v


def flag(name: str, default: bool | None) -> bool | None:
    v = env(name)
    if v is None:
        return default
    low = v.strip().lower()
    if low in ("true", "1", "yes", "on"):
        return True
    if low in ("false", "0", "no", "off"):
        return False
    raise ConfigError(f"{PFX}{name} must be true or false, got {v!r}")


def scalar(v: object) -> str:
    return json.dumps(v, ensure_ascii=False)


def emit(d: dict, indent: int = 0) -> list[str]:
    out: list[str] = []
    pad = "  " * indent
    for k, v in d.items():
        if isinstance(v, dict):
            if v:
                out.append(f"{pad}{k}:")
                out.extend(emit(v, indent + 1))
        elif isinstance(v, list):
            if v:
                out.append(f"{pad}{k}:")
                out.extend(f"{pad}  - {scalar(i)}" for i in v)
        elif v is not None:
            out.append(f"{pad}{k}: {scalar(v)}")
    return out


def http_url(name: str, value: str) -> str:
    if not re.match(r"^https?://[^\s/]+", value):
        raise ConfigError(f"{PFX}{name} must be an http(s) URL, got {value!r}")
    return value.rstrip("/")


def build_oidc() -> dict | None:
    mode = (env("SSO_MODE", "none") or "none").strip().lower()
    if mode not in MODES:
        raise ConfigError(f"{PFX}SSO_MODE must be one of {', '.join(MODES)}, got {mode!r}")
    if mode == "none":
        return None

    client_id = env("OIDC_CLIENT_ID")
    if not client_id:
        raise ConfigError(f"SSO is on ({mode}) but {PFX}OIDC_CLIENT_ID is not set")

    preset = CASDOOR_DEFAULTS if mode == "casdoor" else {}

    discovery = env("OIDC_DISCOVERY_URL")
    if not discovery:
        if mode == "casdoor":
            base = env("CASDOOR_URL")
            if not base:
                raise ConfigError(
                    f"SSO mode casdoor needs {PFX}CASDOOR_URL (the identity provider's base "
                    f"URL) or {PFX}OIDC_DISCOVERY_URL")
            discovery = http_url("CASDOOR_URL", base) + "/.well-known/openid-configuration"
        else:
            raise ConfigError(f"SSO mode oidc needs {PFX}OIDC_DISCOVERY_URL")
    else:
        http_url("OIDC_DISCOVERY_URL", discovery)

    cfg: dict = {"client_id": client_id, "discovery_url": discovery}

    secret = env("OIDC_CLIENT_SECRET")
    if secret:
        cfg["client_secret"] = secret

    dn = env("OIDC_DISPLAY_NAME", preset.get("display_name"))
    if dn:
        cfg["display_name"] = dn

    alg = env("OIDC_ID_TOKEN_SIGNING_ALG", preset.get("alg"))
    if alg:
        if alg not in ALGS:
            raise ConfigError(f"{PFX}OIDC_ID_TOKEN_SIGNING_ALG must be one of {', '.join(ALGS)}, got {alg!r}")
        cfg["id_token_signing_alg"] = alg

    gs = env("OIDC_GROUPS_SCOPE")
    if gs:
        cfg["groups_scope"] = gs
    extra = env("OIDC_ADDITIONAL_SCOPES")
    if extra:
        cfg["additional_scopes"] = [s.strip() for s in extra.split(",") if s.strip()]

    claims = {
        "username": env("OIDC_CLAIM_USERNAME", preset.get("claim_username")),
        "display_name": env("OIDC_CLAIM_DISPLAY_NAME", preset.get("claim_display_name")),
        "groups": env("OIDC_CLAIM_GROUPS", preset.get("claim_groups")),
    }
    cfg["claims"] = {k: v for k, v in claims.items() if v}

    roles = {
        "admin": env("OIDC_ROLE_ADMIN", preset.get("role_admin")),
        "user": env("OIDC_ROLE_USER", preset.get("role_user")),
        "read_only": env("OIDC_ROLE_READ_ONLY", preset.get("role_read_only")),
    }
    cfg["roles"] = {k: v for k, v in roles.items() if v}

    features = {
        "automatic_user_linking": flag("OIDC_AUTOMATIC_USER_LINKING", None),
        "require_existing_user": flag("OIDC_REQUIRE_EXISTING_USER", None),
        "automatic_person_creation": flag("OIDC_AUTOMATIC_PERSON_CREATION", None),
        "disable_rfc7636": flag("OIDC_DISABLE_PKCE", None),
        "include_groups_scope": flag("OIDC_INCLUDE_GROUPS_SCOPE", None),
        "force_https": flag("OIDC_FORCE_HTTPS", None),
        "default_redirect": flag("OIDC_DEFAULT_REDIRECT", None),
    }
    cfg["features"] = {k: v for k, v in features.items() if v is not None}

    if features["automatic_user_linking"]:
        print("hugmesh: WARNING: automatic_user_linking is on. Any identity whose username "
              "matches a Home Assistant user takes over that user, MFA included. Turn it off "
              "once existing users are migrated.", file=sys.stderr)

    net: dict = {}
    tv = flag("OIDC_TLS_VERIFY", None)
    if tv is not None:
        net["tls_verify"] = tv
        if tv is False:
            print("hugmesh: WARNING: TLS verification of the identity provider is OFF.",
                  file=sys.stderr)
    ca = env("OIDC_TLS_CA_FILE")
    if ca:
        if not Path(ca).is_file():
            raise ConfigError(f"{PFX}OIDC_TLS_CA_FILE points at {ca}, which is not a file")
        net["tls_ca_path"] = ca
    if net:
        cfg["network"] = net
    return cfg


def build_http() -> dict | None:
    proxies = env("TRUSTED_PROXIES")
    if not proxies:
        return None
    nets = [p.strip() for p in proxies.split(",") if p.strip()]
    for n in nets:
        if not re.match(r"^[0-9a-fA-F:.]+(/\d{1,3})?$", n):
            raise ConfigError(f"{PFX}TRUSTED_PROXIES has {n!r}, which is not an address or CIDR")
    return {"use_x_forwarded_for": True, "trusted_proxies": nets}


def install_component() -> None:
    src = SHARE / "custom_components" / "auth_oidc"
    dst = CONFIG / "custom_components" / "auth_oidc"
    if not src.is_dir():
        raise ConfigError(f"the image has no {src}; it was built without the SSO component")
    dst.parent.mkdir(parents=True, exist_ok=True)
    if dst.exists():
        shutil.rmtree(dst)
    shutil.copytree(src, dst)


def managed_block(have_oidc: bool, have_http: bool, existing: str) -> str:
    lines = [BEGIN]
    if have_oidc:
        lines.append("auth_oidc: !include hugmesh/auth_oidc.yaml")
    if have_http:
        if re.search(r"^http:", existing, re.M):
            print("hugmesh: WARNING: configuration.yaml already has its own `http:` section, so "
                  f"{PFX}TRUSTED_PROXIES was not applied. Add use_x_forwarded_for and "
                  "trusted_proxies there yourself.", file=sys.stderr)
        else:
            lines.append("http: !include hugmesh/http.yaml")
    lines.append(END)
    return "\n".join(lines) + "\n"


def write_configuration(have_oidc: bool, have_http: bool) -> None:
    path = CONFIG / "configuration.yaml"
    if path.exists():
        text = path.read_text(encoding="utf-8")
    else:
        text = "# Loads the default set of integrations. Do not remove.\ndefault_config:\n\n"
    stripped = re.sub(rf"\n?{re.escape(BEGIN)}.*?{re.escape(END)}\n?", "\n", text, flags=re.S)
    if have_oidc and re.search(r"^auth_oidc:", stripped, re.M):
        raise ConfigError("configuration.yaml already has its own `auth_oidc:` section; remove it "
                          f"or set {PFX}SSO_MODE=none, so there is one source of truth")
    block = managed_block(have_oidc, have_http, stripped)
    out = stripped.rstrip("\n") + "\n\n" + block
    path.write_text(out, encoding="utf-8")


def main() -> int:
    try:
        oidc = build_oidc()
        http = build_http()
    except ConfigError as e:
        print(f"hugmesh: configuration error: {e}", file=sys.stderr)
        return 1

    gen = CONFIG / "hugmesh"
    gen.mkdir(parents=True, exist_ok=True)
    for name, body in (("auth_oidc.yaml", oidc), ("http.yaml", http)):
        target = gen / name
        if body is None:
            if target.exists():
                target.unlink()
            continue
        # secrets live in this file, so it is not world-readable
        target.write_text("\n".join(emit(body)) + "\n", encoding="utf-8")
        os.chmod(target, 0o600)

    try:
        install_component()
        write_configuration(oidc is not None, http is not None)
    except ConfigError as e:
        print(f"hugmesh: configuration error: {e}", file=sys.stderr)
        return 1
    print(f"hugmesh: single sign-on {'ON (' + (env('SSO_MODE') or '') + ')' if oidc else 'off'}; "
          f"trusted proxies {'set' if http else 'not set'}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
