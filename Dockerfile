# hugmesh-homeassistant: the upstream Home Assistant Core image, pinned by index digest,
# plus single sign-on and a start-up step that renders HugMesh's settings.
#
# What is added, and nothing else:
#   * the auth_oidc custom component (christiaangoossens/hass-oidc-auth, MIT), release zip pinned by
#     sha256 and verified by the build, so Home Assistant can sign people in through any OpenID Connect
#     provider, including the HugMesh identity provider (Casdoor);
#   * /etc/cont-init.d/50-hugmesh.sh, which turns HUGMESH_HA_* settings into configuration
#     before Home Assistant starts (README.md lists them all).
# Home Assistant itself is not rebuilt or patched; this is the upstream image.
ARG HA_VERSION=2026.12.0
ARG HA_DIGEST=sha256:c9919da0a62f34530d1c640e15c4ec145e86360e22c30d6c55fb59304824f6b6
ARG OIDC_VERSION=1.4.0
ARG OIDC_SHA256=b0d27b8128ccc9bdca9f0962fd5fa44c5c790c34fa6c01851b73a8ac4b43a0fb
ARG OIDC_URL=https://github.com/christiaangoossens/hass-oidc-auth/releases/download/v${OIDC_VERSION}/hass-oidc-auth.zip

# The release zip, not the git tree: the stylesheet of the sign-in pages is built in the
# project's release workflow and is not in git. Pinned by sha256 and unpacked only after the
# checksum matches, plus a check that the manifest names the version we think we pinned.
FROM --platform=$BUILDPLATFORM alpine:3.22 AS oidc
ARG OIDC_VERSION
ARG OIDC_SHA256
ARG OIDC_URL
RUN apk add --no-cache curl unzip \
 && curl -fsSL --retry 5 --retry-delay 5 -o /oidc.zip "${OIDC_URL}" \
 && echo "${OIDC_SHA256}  /oidc.zip" | sha256sum -c - \
 && mkdir -p /out/auth_oidc && unzip -q /oidc.zip -d /out/auth_oidc \
 && grep -q "\"version\": \"${OIDC_VERSION}\"" /out/auth_oidc/manifest.json \
 && test -f /out/auth_oidc/static/style.css

FROM ghcr.io/home-assistant/home-assistant:${HA_VERSION}@${HA_DIGEST}
ARG HA_VERSION
ARG OIDC_VERSION
ARG OIDC_SHA256
COPY --from=oidc /out/auth_oidc /usr/local/share/hugmesh/custom_components/auth_oidc
COPY --chmod=0755 rootfs/ /
LABEL org.opencontainers.image.title="hugmesh-homeassistant" \
      org.opencontainers.image.description="Home Assistant Core with single sign-on (OpenID Connect) and HugMesh start-up configuration" \
      org.opencontainers.image.source="https://github.com/hugmesh/hugmesh-homeassistant" \
      org.opencontainers.image.licenses="Apache-2.0" \
      net.hugmesh.homeassistant.version="${HA_VERSION}" \
      net.hugmesh.oidc-auth.version="${OIDC_VERSION}" \
      net.hugmesh.oidc-auth.sha256="${OIDC_SHA256}"
