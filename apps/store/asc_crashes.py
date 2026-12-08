# Reads the crash reports testers shared from TestFlight (the Share button on the "crashed" box) and prints
# the build, device, time and the crash log itself, so a crash can be fixed without Xcode Organizer.
# It only reads. Tester names and email addresses are left out because this repo's Actions logs are public.
# Run by .github/workflows/crashes.yml. Env: ASC_KEY, ASC_KEY_ID, ASC_ISSUER_ID, LIMIT.

import os, sys, time
import jwt, requests

API = "https://api.appstoreconnect.apple.com"
BUNDLE = "dev.paulobrien.lantern"
LIMIT = int(os.environ.get("LIMIT") or 5)


def token():
    now = int(time.time())
    return jwt.encode({"iss": os.environ["ASC_ISSUER_ID"], "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"},
                      os.environ["ASC_KEY"], algorithm="ES256", headers={"kid": os.environ["ASC_KEY_ID"], "typ": "JWT"})


def call(path):
    r = requests.get(API + path, headers={"Authorization": "Bearer " + token()}, timeout=60)
    if r.status_code != 200:
        raise RuntimeError(f"GET {path}: {r.status_code} {r.text[:800]}")
    return r.json()


app = call(f"/v1/apps?filter[bundleId]={BUNDLE}")["data"][0]["id"]
subs = call(f"/v1/apps/{app}/betaFeedbackCrashSubmissions?sort=-createdDate&limit={LIMIT}&include=build")
builds = {b["id"]: b["attributes"].get("version") for b in subs.get("included", []) if b["type"] == "builds"}
print(f"{len(subs['data'])} crash report(s) shared from TestFlight (newest first)\n")
SKIP = {"email", "firstName", "lastName", "tester"}
for s in subs["data"]:
    a = {k: v for k, v in s["attributes"].items() if k not in SKIP and v not in (None, "")}
    bid = (s.get("relationships", {}).get("build", {}).get("data") or {}).get("id")
    print("=" * 100)
    print(f"build {builds.get(bid, '?')}  " + "  ".join(f"{k}={v}" for k, v in a.items()))
    try:
        log = call(f"/v1/betaFeedbackCrashSubmissions/{s['id']}/crashLog")["data"]["attributes"].get("logText") or ""
    except RuntimeError as e:
        print(f"   no crash log: {e}"); continue
    print(log[:60000])
