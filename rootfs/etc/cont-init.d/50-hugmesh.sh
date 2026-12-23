#!/usr/bin/with-contenv bash
# Runs once at container start, before Home Assistant. See render-config.py.
set -eu
mkdir -p /config
exec python3 /usr/local/share/hugmesh/render-config.py
