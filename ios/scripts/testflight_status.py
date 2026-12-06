"""Prints the app's latest App Store Connect builds: version, build number, processing state and
TestFlight state. Needs ASC_KEY_ID, ASC_ISSUER_ID and KEY_PATH (the .p8 file); pip: pyjwt cryptography."""
import json, os, time, urllib.request, urllib.parse
import jwt

BUNDLE = "io.github.isochromic.tv"
key = open(os.environ["KEY_PATH"]).read()
token = jwt.encode({"iss": os.environ["ASC_ISSUER_ID"], "iat": int(time.time()), "exp": int(time.time()) + 600,
                    "aud": "appstoreconnect-v1"}, key, algorithm="ES256", headers={"kid": os.environ["ASC_KEY_ID"]})

def get(path, **q):
    url = "https://api.appstoreconnect.apple.com/v1/" + path + ("?" + urllib.parse.urlencode(q) if q else "")
    req = urllib.request.Request(url, headers={"Authorization": "Bearer " + token})
    return json.load(urllib.request.urlopen(req))

apps = get("apps", **{"filter[bundleId]": BUNDLE})["data"]
if not apps:
    raise SystemExit(f"No App Store Connect app with bundle id {BUNDLE}")
app = apps[0]
print(f"App: {app['attributes']['name']} (id {app['id']})")
res = get("builds", **{"filter[app]": app["id"], "sort": "-uploadedDate", "limit": "10",
                       "include": "preReleaseVersion,buildBetaDetail"})
inc = {(i["type"], i["id"]): i["attributes"] for i in res.get("included", [])}
print(f"{'version':<9}{'build':<7}{'uploaded':<22}{'processing':<13}{'internal testing':<22}{'expired'}")
for b in res["data"]:
    a, r = b["attributes"], b["relationships"]
    pv = (r.get("preReleaseVersion", {}).get("data") or {})
    bd = (r.get("buildBetaDetail", {}).get("data") or {})
    ver = inc.get(("preReleaseVersions", pv.get("id")), {}).get("version", "?")
    beta = inc.get(("buildBetaDetails", bd.get("id")), {}).get("internalBuildState", "?")
    print(f"{ver:<9}{a['version']:<7}{a['uploadedDate'][:19]:<22}{a['processingState']:<13}{beta:<22}{a.get('expired')}")
