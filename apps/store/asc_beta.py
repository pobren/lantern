# Prints JMAP Connect's TestFlight groups: which builds each one has, whether Apple's Beta App Review passed,
# and how many testers are invited, accepted or installed. It only reads.
# Tester names and email addresses are never printed because this repo's Actions logs are public.
# Run by .github/workflows/beta-status.yml. Env: ASC_KEY, ASC_KEY_ID, ASC_ISSUER_ID.

import os, time
from collections import Counter
import jwt, requests

API = "https://api.appstoreconnect.apple.com"
BUNDLE = "dev.paulobrien.lantern"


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
groups = call(f"/v1/apps/{app}/betaGroups?limit=50")["data"]
for g in groups:
    a = g["attributes"]
    kind = "internal" if a.get("isInternalGroup") else "external"
    print("=" * 80)
    print(f"Group: {a.get('name')} ({kind})")
    builds = call(f"/v1/betaGroups/{g['id']}/builds?limit=50")["data"] if not a.get("isInternalGroup") else []
    if kind == "external" and not builds:
        print("  No builds added to this group yet")
    builds.sort(key=lambda b: int(b["attributes"].get("version") or 0), reverse=True)
    for b in builds[:8]:
        v = b["attributes"].get("version")
        try:
            sub = call(f"/v1/builds/{b['id']}/betaAppReviewSubmission")["data"]
            review = sub["attributes"].get("betaReviewState") if sub else "not submitted"
        except RuntimeError:
            review = "not submitted"
        try:
            det = call(f"/v1/builds/{b['id']}/buildBetaDetail")["data"]["attributes"]
            ext = det.get("externalBuildState")
        except RuntimeError:
            ext = "?"
        print(f"  Build {v}: beta review {review}, external state {ext}, expired {b['attributes'].get('expired')}")
    testers = call(f"/v1/betaGroups/{g['id']}/betaTesters?limit=200")["data"]
    states = Counter(t["attributes"].get("state") or "?" for t in testers)
    print(f"  Testers: {len(testers)} " + ", ".join(f"{k} {n}" for k, n in states.items()))
