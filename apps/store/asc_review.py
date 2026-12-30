# App Review help for JMAP Connect 1.0, kept apart from asc_listing.py so it never touches screenshots or text:
#   notes   puts apps/store/review-notes.txt in the App Review notes of the iPhone/iPad and Mac versions
#   attach  adds a file (the screen recording, path in ATTACH) as an App Review attachment on the iPhone/iPad version
#   status  just prints where each version stands
#   submit  sends the version for App Review, only when Paul has said go (commit tag [review submit]; 1.3 sent 7 Dec 2026, 1.4 sent 9 Dec 2026, 1.6 sent 17 Dec 2026, 1.7 build 399 sent 19 Dec 2026, 1.8 build 409 sent 30 Dec 2026)
# Other modes never submit. Run by .github/workflows/review.yml. Env: ASC_KEY, ASC_KEY_ID, ASC_ISSUER_ID, MODE, ATTACH.

import hashlib, json, os, sys, time
import jwt, requests

API = "https://api.appstoreconnect.apple.com"
HERE = os.path.dirname(os.path.abspath(__file__))
BUNDLE = "dev.paulobrien.lantern"
VERSION = json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "listing.json")))["version"]
MODE = os.environ.get("MODE", "status")


def token():
    now = int(time.time())
    return jwt.encode({"iss": os.environ["ASC_ISSUER_ID"], "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"},
                      os.environ["ASC_KEY"], algorithm="ES256", headers={"kid": os.environ["ASC_KEY_ID"], "typ": "JWT"})


def call(method, path, body=None, ok=(200, 201, 204)):
    r = requests.request(method, API + path, json=body, headers={"Authorization": "Bearer " + token()}, timeout=60)
    if r.status_code not in ok:
        raise RuntimeError(f"{method} {path}: {r.status_code} {r.text[:800]}")
    return r.json() if r.text else {}


app = call("GET", f"/v1/apps?filter[bundleId]={BUNDLE}")["data"][0]["id"]
notes = open(os.path.join(HERE, "review-notes.txt")).read().strip()
assert len(notes) <= 4000, f"notes are {len(notes)} characters, Apple allows 4000"
failed = False

for platform in ("IOS", "MAC_OS"):
    versions = call("GET", f"/v1/apps/{app}/appStoreVersions?filter[platform]={platform}&filter[versionString]={VERSION}")["data"]
    if not versions:
        print(f"{platform}: no version {VERSION}"); continue
    v = versions[0]
    print(f"{platform} {VERSION}: {v['attributes']['appStoreState']}")
    detail = call("GET", f"/v1/appStoreVersions/{v['id']}/appStoreReviewDetail").get("data")
    if not detail:
        print("   no App Review details yet"); continue
    if MODE == "notes":
        try:
            call("PATCH", f"/v1/appStoreReviewDetails/{detail['id']}", {"data": {"type": "appStoreReviewDetails", "id": detail["id"],
                 "attributes": {"notes": notes, "demoAccountRequired": False}}})
            print(f"   notes updated ({len(notes)} characters)")
        except RuntimeError as e:
            failed = True
            print(f"   couldn't update notes: {e}")
    if MODE == "attach" and platform == "IOS":
        path = os.environ["ATTACH"]
        data = open(path, "rb").read()
        a = call("POST", "/v1/appStoreReviewAttachments", {"data": {"type": "appStoreReviewAttachments",
                 "attributes": {"fileName": os.path.basename(path), "fileSize": len(data)},
                 "relationships": {"appStoreReviewDetail": {"data": {"type": "appStoreReviewDetails", "id": detail["id"]}}}}})["data"]
        for op in a["attributes"]["uploadOperations"]:
            part = data[op["offset"]:op["offset"] + op["length"]]
            headers = {h["name"]: h["value"] for h in op.get("requestHeaders", [])}
            r = requests.request(op["method"], op["url"], data=part, headers=headers, timeout=300)
            if r.status_code >= 300:
                raise RuntimeError(f"upload part {r.status_code}")
        call("PATCH", f"/v1/appStoreReviewAttachments/{a['id']}", {"data": {"type": "appStoreReviewAttachments", "id": a["id"],
             "attributes": {"uploaded": True, "sourceFileChecksum": hashlib.md5(data).hexdigest()}}})
        print(f"   attached {os.path.basename(path)} ({len(data) // 1_000_000} MB)")
    for att in call("GET", f"/v1/appStoreReviewDetails/{detail['id']}/appStoreReviewAttachments").get("data", []):
        st = att["attributes"].get("assetDeliveryState") or {}
        print(f"   attachment: {att['attributes'].get('fileName')} {st.get('state', '')}")

if MODE == "submit":
    for platform in [p for p in (os.environ.get("PLATFORMS") or "IOS MAC_OS").split() if p]:
        versions = call("GET", f"/v1/apps/{app}/appStoreVersions?filter[platform]={platform}&filter[versionString]={VERSION}")["data"]
        if not versions:
            print(f"{platform}: no version {VERSION} to submit"); failed = True; continue
        v = versions[0]
        if v["attributes"]["appStoreState"] != "PREPARE_FOR_SUBMISSION":
            print(f"{platform} {VERSION}: already {v['attributes']['appStoreState']}, not submitting"); continue
        try:
            # A try that Apple errored part way through leaves an open, empty submission: use that one again.
            open_subs = call("GET", f"/v1/reviewSubmissions?filter[app]={app}&filter[platform]={platform}&filter[state]=READY_FOR_REVIEW").get("data", [])
            sub = open_subs[0] if open_subs else call("POST", "/v1/reviewSubmissions", {"data": {"type": "reviewSubmissions", "attributes": {"platform": platform},
                       "relationships": {"app": {"data": {"type": "apps", "id": app}}}}})["data"]
            items = call("GET", f"/v1/reviewSubmissions/{sub['id']}/items").get("data", [])
            if not items:
              call("POST", "/v1/reviewSubmissionItems", {"data": {"type": "reviewSubmissionItems",
                   "relationships": {"reviewSubmission": {"data": {"type": "reviewSubmissions", "id": sub["id"]}},
                                     "appStoreVersion": {"data": {"type": "appStoreVersions", "id": v["id"]}}}}})
            call("PATCH", f"/v1/reviewSubmissions/{sub['id']}", {"data": {"type": "reviewSubmissions", "id": sub["id"], "attributes": {"submitted": True}}})
            print(f"{platform} {VERSION}: submitted for review")
        except RuntimeError as e:
            failed = True
            print(f"{platform} {VERSION}: couldn't submit: {e}")

sys.exit(1 if failed else 0)
