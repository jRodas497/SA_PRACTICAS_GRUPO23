#!/usr/bin/env python3
"""Muestra kid, aud y roles de tokens NUEVOS (admin1 y Reportes) sin imprimirlos. Lee .env.
Útil tras ./scripts/simular-fallas.sh."""

import base64, hashlib, html, http.cookiejar, json, os, re, secrets, sys
import urllib.error, urllib.parse, urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
env = {}
with open(os.path.join(ROOT, ".env")) as f:
    for line in f:
        if "=" in line and not line.startswith("#"):
            k, v = line.rstrip("\n").split("=", 1); env[k] = v
KC = env.get("KEYCLOAK_PUBLIC_URL", "http://localhost:18080")
BASE = f"{KC}/realms/ticketera/protocol/openid-connect"
ISS = f"{KC}/realms/ticketera"
CLIENT = env.get("WEB_CLIENT_ID", "ticketera-web")
REDIR = "http://localhost:3000/"
AUD = env.get("CATALOGO_AUDIENCE", "ticketera-catalogo")
PWD = env["DEV_USER_PASSWORD"]


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *a, **k): return None


def post(url, data):
    req = urllib.request.Request(url, urllib.parse.urlencode(data).encode())
    try:
        with urllib.request.urlopen(req) as r: raw = r.read(); return r.status, (json.loads(raw) if raw else {})
    except urllib.error.HTTPError as e: return e.code, json.loads(e.read() or b"{}")


def claims(jwt):
    p = jwt.split(".")[1]; p += "=" * (-len(p) % 4)
    return json.loads(base64.urlsafe_b64decode(p))


def pkce_login(user, password, use_pkce=True):
    jar = http.cookiejar.CookieJar()
    op = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(jar), NoRedirect)
    ver = secrets.token_urlsafe(48)
    chal = base64.urlsafe_b64encode(hashlib.sha256(ver.encode()).digest()).rstrip(b"=").decode()
    q = {"client_id": CLIENT, "response_type": "code", "scope": "openid",
         "redirect_uri": REDIR, "state": "st"}
    if use_pkce: q.update(code_challenge=chal, code_challenge_method="S256")
    try: page = op.open(f"{BASE}/auth?" + urllib.parse.urlencode(q)).read().decode()
    except urllib.error.HTTPError as e:   # sin PKCE Keycloak redirige con error
        return None, e.headers.get("Location", "")
    for ck in jar: ck.secure = False   # Keycloak marca Secure; los navegadores lo aceptan en localhost
    action = html.unescape(re.search(r'action="([^"]+)"', page).group(1))
    body = urllib.parse.urlencode({"username": user, "password": password}).encode()
    try: op.open(urllib.request.Request(action, body))
    except urllib.error.HTTPError as e: loc = e.headers["Location"]
    code = urllib.parse.parse_qs(urllib.parse.urlparse(loc).query).get("code", [None])[0]
    if not code: return None, loc
    st, tok = post(f"{BASE}/token", {"grant_type": "authorization_code", "client_id": CLIENT,
                                     "code": code, "redirect_uri": REDIR, "code_verifier": ver})
    return (tok if st == 200 else None), st

def kid(jwt):
    h = jwt.split(".")[0]; h += "=" * (-len(h) % 4)
    return json.loads(base64.urlsafe_b64decode(h))["kid"][:8]

ROLES = {"comprador", "organizador", "administrador"}
tok, _ = pkce_login("admin1", PWD)
if tok:
    c = claims(tok["access_token"])
    print("admin1   kid=%s aud=%s roles=%s" % (kid(tok["access_token"]), c.get("aud"), sorted(ROLES & set(c.get("realm_access", {}).get("roles", [])))))
else:
    print("admin1   no se pudo autenticar")
st, r = post(f"{BASE}/token", {"grant_type": "client_credentials", "client_id": "ticketera-reportes",
                               "client_secret": env["REPORTES_CLIENT_SECRET"]})
if st == 200:
    c = claims(r["access_token"])
    print("reportes kid=%s aud=%s roles=%s" % (kid(r["access_token"]), c.get("aud"), sorted(ROLES & set(c.get("realm_access", {}).get("roles", [])))))
else:
    print("reportes HTTP", st)
