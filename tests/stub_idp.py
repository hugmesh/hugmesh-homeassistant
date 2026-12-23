#!/usr/bin/env python3
"""A just-enough OpenID Connect discovery + JWKS server for the smoke test.

It answers the two documents Home Assistant's auth_oidc component fetches when someone starts
signing in. It never issues a token: the smoke test proves the sign-in REDIRECT is built right
(client id, PKCE, scopes, callback), not a full login.
"""
import json
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

BASE = sys.argv[1].rstrip("/")  # the URL Home Assistant reaches this server at


class H(BaseHTTPRequestHandler):
    def _json(self, obj):
        body = json.dumps(obj).encode()
        self.send_response(200)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path.endswith("/.well-known/openid-configuration"):
            self._json({
                "issuer": BASE,
                "authorization_endpoint": f"{BASE}/login/oauth/authorize",
                "token_endpoint": f"{BASE}/api/login/oauth/access_token",
                "userinfo_endpoint": f"{BASE}/api/userinfo",
                "jwks_uri": f"{BASE}/.well-known/jwks",
                "response_types_supported": ["code"],
                "subject_types_supported": ["public"],
                "id_token_signing_alg_values_supported": ["RS256"],
                "scopes_supported": ["openid", "profile", "email", "roles", "groups"],
                "code_challenge_methods_supported": ["S256"],
                "token_endpoint_auth_methods_supported": ["client_secret_post", "none"],
            })
        elif self.path.endswith("/.well-known/jwks"):
            self._json({"keys": []})
        else:
            self.send_response(404)
            self.end_headers()

    def log_message(self, *a):
        pass


HTTPServer(("0.0.0.0", int(sys.argv[2]) if len(sys.argv) > 2 else 8080), H).serve_forever()
