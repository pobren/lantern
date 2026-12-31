# Shares an iPhone/iPad TestFlight build with the external "Friends" group through a public link, for testers we
# only know by a social media handle (first: Dan, iPhone Duo, 31 Dec 2026). Steps, each skipped if already done:
#   1. waits until the build has finished processing,
#   2. sets its "What to Test" text,
#   3. adds it to the Friends group,
#   4. sends it to Apple's Beta App Review,
#   5. turns on the group's public link with a small limit and prints the link.
# The link appears in this repo's Actions log, so it has a tester limit (LINK_LIMIT, default 10); Paul can turn the
# link off in App Store Connect once the tester has joined. No tester names or email addresses are printed.
# Run by .github/workflows/beta-share.yml. Env: ASC_KEY, ASC_KEY_ID, ASC_ISSUER_ID, BUILD (empty = newest iOS build),
# GROUP (default Friends), WHAT_TO_TEST, LINK_LIMIT.

import os, sys, time
import jwt, requests

API = "https://api.appstoreconnect.apple.com"
BUNDLE = "dev.paulobrien.lantern"


def token():
    now = int(time.time())
    return jwt.encode({"iss": os.environ["ASC_ISSUER_ID"], "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"},
                      os.environ["ASC_KEY"], algorithm="ES256", headers={"kid": os.environ["ASC_KEY_ID"], "typ": "JWT"})


def call(method, path, body=None, ok=(200, 201, 204)):
    r = requests.request(method, API + path, json=body, timeout=60,
                         headers={"Authorization": "Bearer " + token(), "Content-Type": "application/json"})
    if r.status_code not in ok:
        raise RuntimeError(f"{method} {path}: {r.status_code} {r.text[:800]}")
    return r.json() if r.text else {}


app = call("GET", f"/v1/apps?filter[bundleId]={BUNDLE}")["data"][0]["id"]
want = os.environ.get("BUILD", "").strip()
group_name = os.environ.get("GROUP", "").strip() or "Friends"
limit = int(os.environ.get("LINK_LIMIT", "").strip() or 10)
what = os.environ.get("WHAT_TO_TEST", "").strip()

# 1. The build, once processed.
for attempt in range(60):
    q = f"/v1/builds?filter[app]={app}&filter[preReleaseVersion.platform]=IOS&sort=-uploadedDate&limit=1"
    if want:
        q += f"&filter[version]={want}"
    data = call("GET", q)["data"]
    if data and data[0]["attributes"].get("processingState") == "VALID":
        break
    state = data[0]["attributes"].get("processingState") if data else "not uploaded yet"
    print(f"Build {want or 'newest'}: {state}, waiting")
    time.sleep(60)
else:
    sys.exit("The build didn't finish processing in an hour")
build = data[0]
bid, version = build["id"], build["attributes"]["version"]
print(f"Build {version} is processed")

# 2. What to Test.
if what:
    locs = call("GET", f"/v1/builds/{bid}/betaBuildLocalizations")["data"]
    if locs:
        for loc in locs:
            call("PATCH", f"/v1/betaBuildLocalizations/{loc['id']}",
                 {"data": {"type": "betaBuildLocalizations", "id": loc["id"], "attributes": {"whatsNew": what}}})
    else:
        call("POST", "/v1/betaBuildLocalizations",
             {"data": {"type": "betaBuildLocalizations", "attributes": {"locale": "en-GB", "whatsNew": what},
                       "relationships": {"build": {"data": {"type": "builds", "id": bid}}}}})
    print("What to Test set")

# 3. Into the group.
groups = call("GET", f"/v1/apps/{app}/betaGroups?limit=50")["data"]
group = next((g for g in groups if g["attributes"].get("name") == group_name and not g["attributes"].get("isInternalGroup")), None)
if not group:
    sys.exit(f"No external TestFlight group called {group_name}")
gid = group["id"]
in_group = {b["id"] for b in call("GET", f"/v1/betaGroups/{gid}/builds?limit=200")["data"]}
if bid not in in_group:
    call("POST", f"/v1/betaGroups/{gid}/relationships/builds", {"data": [{"type": "builds", "id": bid}]})
    print(f"Added build {version} to {group_name}")
else:
    print(f"Build {version} is already in {group_name}")

# 4. Beta App Review.
try:
    sub = call("GET", f"/v1/builds/{bid}/betaAppReviewSubmission")["data"]
except RuntimeError:
    sub = None
if sub:
    print("Beta App Review:", sub["attributes"].get("betaReviewState"))
else:
    call("POST", "/v1/betaAppReviewSubmissions",
         {"data": {"type": "betaAppReviewSubmissions",
                   "relationships": {"build": {"data": {"type": "builds", "id": bid}}}}})
    print("Sent to Beta App Review")

# 5. Public link.
attrs = call("PATCH", f"/v1/betaGroups/{gid}",
             {"data": {"type": "betaGroups", "id": gid,
                       "attributes": {"publicLinkEnabled": True, "publicLinkLimitEnabled": True,
                                      "publicLinkLimit": limit}}})["data"]["attributes"]
print(f"Public link (limit {attrs.get('publicLinkLimit')} testers): {attrs.get('publicLink')}")
det = call("GET", f"/v1/builds/{bid}/buildBetaDetail")["data"]["attributes"]
print("External state:", det.get("externalBuildState"))
