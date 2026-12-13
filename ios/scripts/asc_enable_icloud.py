"""Turns on the iCloud capability (key-value storage; no CloudKit) for the app's bundle id in the
Apple Developer account, so cloud signing can put the iCloud entitlement in the provisioning profile.
Safe to run every time: does nothing when it's already on.
Needs ASC_KEY_ID, ASC_ISSUER_ID and KEY_PATH (the .p8 file); pip: pyjwt cryptography."""
import json, os, sys, time, urllib.error, urllib.parse, urllib.request
import jwt

BUNDLE = "io.github.isochromic.tv"
key = open(os.environ["KEY_PATH"]).read()
token = jwt.encode({"iss": os.environ["ASC_ISSUER_ID"], "iat": int(time.time()), "exp": int(time.time()) + 600,
                    "aud": "appstoreconnect-v1"}, key, algorithm="ES256", headers={"kid": os.environ["ASC_KEY_ID"]})


def call(method, path, body=None, **q):
    url = "https://api.appstoreconnect.apple.com/v1/" + path + ("?" + urllib.parse.urlencode(q) if q else "")
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method, headers={
        "Authorization": "Bearer " + token, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req) as r:
            return json.load(r)
    except urllib.error.HTTPError as e:
        print(f"{method} {path}: HTTP {e.code}: {e.read().decode(errors='replace')[:800]}")
        raise


ids = [b for b in call("GET", "bundleIds", **{"filter[identifier]": BUNDLE, "limit": "50"})["data"]
       if b["attributes"]["identifier"] == BUNDLE]
if not ids:
    sys.exit(f"No bundle id {BUNDLE} in the developer account")
for b in ids:
    caps = call("GET", f"bundleIds/{b['id']}/bundleIdCapabilities")["data"]
    names = sorted(c["attributes"]["capabilityType"] for c in caps)
    print(f"{BUNDLE} ({b['attributes'].get('platform')}): {', '.join(names) or 'no capabilities'}")
    if "ICLOUD" in names:
        print("iCloud is already on.")
        continue
    call("POST", "bundleIdCapabilities", {"data": {
        "type": "bundleIdCapabilities",
        "attributes": {"capabilityType": "ICLOUD",
                       "settings": [{"key": "ICLOUD_VERSION", "options": [{"key": "XCODE_6"}]}]},
        "relationships": {"bundleId": {"data": {"type": "bundleIds", "id": b["id"]}}}}})
    print("Turned on iCloud (key-value storage).")
