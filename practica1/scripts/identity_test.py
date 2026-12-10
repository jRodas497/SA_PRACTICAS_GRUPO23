#!/usr/bin/env python3
"""Pruebas de identidad contra Keycloak (T06). Lee .env; no imprime tokens ni secretos.

Cubre: PKCE S256 para los 3 usuarios, claims (iss/aud/exp 300 s/roles), refresh,
logout, rechazo sin PKCE y de password grant, Client Credentials con secret
válido/inválido, y rol de la cuenta de servicio.
"""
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


fails = 0
def check(name, ok, extra=""):
    global fails; fails += (not ok)
    print(("PASS " if ok else "FAIL ") + name + (f"  [{extra}]" if extra else ""))


for user, role in [("comprador1", "comprador"), ("organizador1", "organizador"), ("admin1", "administrador")]:
    tok, _ = pkce_login(user, PWD)
    check(f"PKCE {user}: obtiene tokens", bool(tok))
    if not tok: continue
    c = claims(tok["access_token"])
    aud = c["aud"] if isinstance(c["aud"], list) else [c["aud"]]
    check(f"{user}: iss canónico", c["iss"] == ISS, c["iss"])
    check(f"{user}: aud contiene {AUD}", AUD in aud)
    check(f"{user}: exp-iat = 300 s", c["exp"] - c["iat"] == 300, str(c["exp"] - c["iat"]))
    roles = set(c.get("realm_access", {}).get("roles", []))
    check(f"{user}: rol {role} en realm_access.roles", role in roles)
    check(f"{user}: azp = {CLIENT}", c.get("azp") == CLIENT)
    if user == "comprador1":
        st, r = post(f"{BASE}/token", {"grant_type": "refresh_token", "client_id": CLIENT,
                                       "refresh_token": tok["refresh_token"]})
        check("refresh de usuario renueva access token", st == 200 and "access_token" in r)
        st, _ = post(f"{BASE}/logout", {"client_id": CLIENT, "refresh_token": r.get("refresh_token", "")})
        st2, _ = post(f"{BASE}/token", {"grant_type": "refresh_token", "client_id": CLIENT,
                                        "refresh_token": r.get("refresh_token", "")})
        check("logout invalida el refresh token", st2 == 400, str(st2))

tok, info = pkce_login("comprador1", PWD, use_pkce=False)
check("authorization code SIN PKCE es rechazado", tok is None and "error" in str(info), "")
st, _ = post(f"{BASE}/token", {"grant_type": "password", "client_id": CLIENT,
                               "username": "comprador1", "password": PWD})
check("password grant deshabilitado", st in (400, 401), str(st))

cid = env.get("REPORTES_CLIENT_ID", "ticketera-reportes")
st, r = post(f"{BASE}/token", {"grant_type": "client_credentials", "client_id": cid,
                               "client_secret": env["REPORTES_CLIENT_SECRET"]})
check("Client Credentials con secret válido", st == 200)
if st == 200:
    c = claims(r["access_token"])
    aud = c["aud"] if isinstance(c["aud"], list) else [c["aud"]]
    roles = set(c.get("realm_access", {}).get("roles", []))
    check("reportes: iss canónico", c["iss"] == ISS)
    check(f"reportes: aud contiene {AUD}", AUD in aud)
    check("reportes: exp-iat = 300 s", c["exp"] - c["iat"] == 300)
    check("reportes: rol comprador y sin administrador", "comprador" in roles and "administrador" not in roles, ",".join(sorted(roles & {"comprador","organizador","administrador"})))
    check("reportes: sin refresh token", "refresh_token" not in r)
st, _ = post(f"{BASE}/token", {"grant_type": "client_credentials", "client_id": cid, "client_secret": "incorrecto"})
check("Client Credentials con secret inválido → 401", st == 401, str(st))

print("\nRESULTADO:", "OK" if not fails else f"{fails} fallo(s)")
sys.exit(1 if fails else 0)
