#!/usr/bin/env python3
"""Submits an uploaded build to App Review, with its notes, for the release
workflow (.github/workflows/release.yml):

  ASC_KEY_ID=… ASC_ISSUER_ID=… ASC_KEY_P8="$(cat AuthKey_….p8)" \\
    scripts/app-store.py submit <version> <build> --notes notes.md --notes-zh notes.zh.md

It waits until Apple has processed the build, makes the version on the App
Store (or takes the one being prepared), sets it to go on sale once approved,
gives it the build and CHANGELOG's section as What's New in each language of
the listing, and submits it for review. Running it again goes on where it
stopped; a version already in review with this build is left as it is.

It stops, submitting nothing, when only a person can go on: a version still in
review, one rejected with issues to answer, a draft submission with other
things in it, or a build whose export compliance question has no answer.

  scripts/app-store.py status

only reads: the versions, the latest builds and their export compliance.

App Store Connect's API with the standard library and openssl alone: the key
goes through no third-party action."""

import argparse
import base64
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

API = os.environ.get("ASC_API", "https://api.appstoreconnect.apple.com")
BUNDLE_ID = "com.shellrs.ios"
NOTES_LIMIT = 4000
WAIT = float(os.environ.get("ASC_WAIT", "30"))  # seconds between looks at a build
PROCESSING_LIMIT = 60 * 60  # Apple mostly takes minutes; the build shows a few minutes after its upload

# What a version's state lets us do with it.
EDITABLE = {"PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED", "INVALID_BINARY",
            "READY_FOR_REVIEW"}
SUBMITTED = {"WAITING_FOR_REVIEW", "IN_REVIEW", "WAITING_FOR_EXPORT_COMPLIANCE", "ACCEPTED"}
APPROVED = {"PENDING_DEVELOPER_RELEASE", "PENDING_APPLE_RELEASE", "PROCESSING_FOR_DISTRIBUTION"}


class Stop(Exception):
    """Why the version was not submitted, for the run's log."""


class ApiError(Stop):
    def __init__(self, method, path, status, body):
        try:
            errors = json.loads(body)["errors"]
            details = "; ".join(f"{error.get('code', '')}: {error.get('detail') or error.get('title', '')}"
                                for error in errors)
            # Why a version can't be submitted: under the first error, by what it is about.
            for error in errors:
                for about in (error.get("meta") or {}).get("associatedErrors", {}).values():
                    details += "".join(f"; {one.get('code', '')}: {one.get('detail') or one.get('title', '')}"
                                       for one in about)
        except (ValueError, KeyError, TypeError, AttributeError):
            details = body[:500]
        super().__init__(f"App Store Connect refused {method} {path}: HTTP {status}: {details}")
        self.status = status


def b64url(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=")


def raw_signature(der):
    """An ECDSA signature as JWT wants it, r and s in 32 bytes each, from openssl's DER."""
    def integer(at):
        if der[at] != 2:
            raise ValueError("not an ECDSA signature")
        end = at + 2 + der[at + 1]
        return int.from_bytes(der[at + 2:end], "big").to_bytes(32, "big"), end
    # A P-256 signature is under 128 bytes: every length is one byte.
    r, at = integer(2)
    s, _ = integer(at)
    return r + s


class Connect:
    def __init__(self, key_id, issuer, key):
        self.key_id, self.issuer, self.key = key_id, issuer, key
        self.token, self.expires = None, 0

    def bearer(self):
        """A token of the key's, made again before it expires: Apple takes 20 minutes at most."""
        now = int(time.time())
        if now > self.expires - 120:
            self.expires = now + 15 * 60
            unsigned = b".".join(b64url(json.dumps(part).encode()) for part in (
                {"alg": "ES256", "kid": self.key_id, "typ": "JWT"},
                {"iss": self.issuer, "iat": now, "exp": self.expires, "aud": "appstoreconnect-v1"}))
            # mkstemp makes it readable by this user alone; gone once signed.
            handle, path = tempfile.mkstemp(suffix=".pem")
            try:
                with os.fdopen(handle, "w") as file:
                    file.write(self.key.strip() + "\n")
                signed = subprocess.run(["openssl", "dgst", "-sha256", "-sign", path], input=unsigned,
                                        capture_output=True)
            finally:
                os.remove(path)
            if signed.returncode:
                raise Stop("ASC_KEY_P8 is not a private key openssl can sign with")
            self.token = (unsigned + b"." + b64url(raw_signature(signed.stdout))).decode()
        return self.token

    def call(self, method, path, body=None, **query):
        url = f"{API}{path}" + ("?" + urllib.parse.urlencode(query) if query else "")
        data = json.dumps(body).encode() if body is not None else None
        for attempt in range(1, 6):
            request = urllib.request.Request(url, data=data, method=method, headers={
                "Authorization": f"Bearer {self.bearer()}", "Content-Type": "application/json"})
            try:
                with urllib.request.urlopen(request, timeout=60) as response:
                    return json.loads(response.read() or b"{}")
            except urllib.error.HTTPError as error:
                text = error.read().decode("utf-8", "replace")
                # Only what is safe to ask twice: a POST that failed late may have made its thing.
                if attempt == 5 or not (error.code == 429 or error.code >= 500 and method != "POST"):
                    raise ApiError(method, path, error.code, text) from None
            except OSError as error:
                if attempt == 5 or method == "POST":
                    raise Stop(f"no answer from App Store Connect to {method} {path}: {error}") from None
            time.sleep(min(WAIT, 5 * attempt))

    def get(self, path, **query):
        return self.call("GET", path, **query)["data"]

    def change(self, kind, id, **attributes):
        return self.call("PATCH", f"/v1/{kind}/{id}", {"data": {"type": kind, "id": id, "attributes": attributes}})

    def make(self, kind, attributes=None, **relationships):
        data = {"type": kind, "relationships": {
            name: {"data": {"type": type, "id": id}} for name, (type, id) in relationships.items()}}
        if attributes:
            data["attributes"] = attributes
        return self.call("POST", f"/v1/{kind}", {"data": data})["data"]


def plain(path):
    """CHANGELOG's Markdown as What's New: plain text, its items with bullets."""
    lines = []
    for line in open(path, encoding="utf-8").read().splitlines():
        line = re.sub(r"\[([^\]]+)\]\([^)]*\)", r"\1", line).replace("**", "").replace("`", "").strip()
        if line.startswith("#"):
            line = line.lstrip("#").strip()
        elif re.match(r"[-*]\s", line):
            line = "• " + line[1:].strip()
        if line or lines and lines[-1]:
            lines.append(line)
    # A heading stands right over its items.
    text = re.sub(r"\n\n(?=• )", "\n", "\n".join(lines).strip())
    if not text:
        raise Stop(f"{path} is empty")
    if len(text) > NOTES_LIMIT:
        raise Stop(f"{path} has {len(text)} characters; What's New takes {NOTES_LIMIT}")
    return text


def find_app(connect):
    apps = [app for app in connect.get("/v1/apps", **{"filter[bundleId]": BUNDLE_ID})
            if app["attributes"]["bundleId"] == BUNDLE_ID]
    if not apps:
        raise Stop(f"the key sees no app {BUNDLE_ID}")
    return apps[0]["id"]


def find_versions(connect, app):
    return connect.get(f"/v1/apps/{app}/appStoreVersions", **{"filter[platform]": "IOS", "limit": 50})


def processed_build(connect, app, version, number):
    """The build, once Apple has processed it."""
    until = time.time() + PROCESSING_LIMIT
    said = None
    while True:
        builds = connect.get("/v1/builds", **{"filter[app]": app, "filter[version]": number,
                                              "filter[preReleaseVersion.version]": version,
                                              "filter[preReleaseVersion.platform]": "IOS"})
        state = builds[0]["attributes"]["processingState"] if builds else "not listed yet"
        if state != said:
            print(f"build {version} ({number}): {state}", flush=True)
            said = state
        if state == "VALID":
            return builds[0]
        if state in ("FAILED", "INVALID"):
            raise Stop(f"Apple refused build {number}: {state}. The reason is in the e-mail from App Store Connect")
        if time.time() > until:
            raise Stop(f"build {number} is still {state} after {PROCESSING_LIMIT // 60} minutes: run this job again later")
        time.sleep(WAIT)


def build_of(connect, version):
    build = connect.call("GET", f"/v1/appStoreVersions/{version}/build").get("data")
    return build and build["id"]


def prepared_version(connect, app, version):
    """The version to submit, made or taken over; the second says whether it is already submitted."""
    versions = find_versions(connect, app)
    state = lambda one: one["attributes"]["appVersionState"]
    name = lambda one: one["attributes"]["versionString"]
    for one in versions:
        if name(one) == version:
            if state(one) in SUBMITTED | APPROVED:
                return one["id"], state(one)
            if state(one) not in EDITABLE:
                raise Stop(f"{version} is already on the App Store ({state(one)}): a new release needs a new version")
            print(f"version {version}: taking the one there ({state(one)})")
            connect.change("appStoreVersions", one["id"], releaseType="AFTER_APPROVAL")
            return one["id"], None
    # The App Store takes one version at a time.
    for one in versions:
        if state(one) in SUBMITTED | APPROVED:
            raise Stop(f"{name(one)} is still {state(one)}: wait for it, or take it out of review in App Store Connect, "
                       "then run this job again")
    for one in versions:
        if state(one) in EDITABLE:
            print(f"version {version}: renamed from {name(one)} ({state(one)}), the one being prepared")
            connect.change("appStoreVersions", one["id"], versionString=version, releaseType="AFTER_APPROVAL")
            return one["id"], None
    made = connect.make("appStoreVersions", {"platform": "IOS", "versionString": version,
                                             "releaseType": "AFTER_APPROVAL"}, app=("apps", app))
    print(f"version {version}: made")
    return made["id"], None


def open_submission(connect, app, version):
    """The review submission to put the version in, and whether it is there already."""
    submissions = connect.get("/v1/reviewSubmissions", **{
        "filter[app]": app, "filter[platform]": "IOS", "filter[state]": "READY_FOR_REVIEW,UNRESOLVED_ISSUES"})
    if any(one["attributes"]["state"] == "UNRESOLVED_ISSUES" for one in submissions):
        raise Stop("App Review has issues open on the last submission: answer them, or cancel it, in App Store Connect, "
                   "then run this job again")
    if not submissions:
        return connect.make("reviewSubmissions", {"platform": "IOS"}, app=("apps", app))["id"], False
    submission = submissions[0]["id"]
    items = connect.get(f"/v1/reviewSubmissions/{submission}/items", include="appStoreVersion", limit=50)
    versions = [((item.get("relationships", {}).get("appStoreVersion") or {}).get("data") or {}).get("id")
                for item in items]
    if any(id != version for id in versions):
        raise Stop("App Store Connect has a draft submission with other things in it: submit or empty it there, "
                   "then run this job again")
    return submission, bool(versions)


def submit(connect, arguments):
    # The notes first: nothing is touched when they won't do.
    chinese, english = plain(arguments.notes_zh), plain(arguments.notes)
    app = find_app(connect)
    build = processed_build(connect, app, arguments.version, arguments.build)
    if build["attributes"].get("usesNonExemptEncryption") is None:
        raise Stop(f"build {arguments.build} has no answer to the export compliance question: answer it for the build in "
                   "App Store Connect › TestFlight, then run this job again; ITSAppUsesNonExemptEncryption in "
                   "Config/Info.plist answers it for every later build (docs/RELEASE.md)")

    version, submitted = prepared_version(connect, app, arguments.version)
    if submitted:
        if build_of(connect, version) != build["id"]:
            raise Stop(f"{arguments.version} is {submitted} with another build: take it out of review in App Store Connect "
                       f"to submit build {arguments.build}")
        print(f"{arguments.version} ({arguments.build}) is already {submitted}")
        return

    connect.call("PATCH", f"/v1/appStoreVersions/{version}/relationships/build",
                 {"data": {"type": "builds", "id": build["id"]}})
    print(f"build {arguments.build}: chosen")
    languages = []
    for one in connect.get(f"/v1/appStoreVersions/{version}/appStoreVersionLocalizations", limit=50):
        locale = one["attributes"]["locale"]
        connect.change("appStoreVersionLocalizations", one["id"],
                       whatsNew=chinese if locale.startswith("zh") else english)
        languages.append(locale)
    print(f"What's New: {', '.join(sorted(languages))}")

    submission, there = open_submission(connect, app, version)
    if not there:
        connect.make("reviewSubmissionItems", reviewSubmission=("reviewSubmissions", submission),
                     appStoreVersion=("appStoreVersions", version))
    state = connect.change("reviewSubmissions", submission, submitted=True)["data"]["attributes"]["state"]
    print(f"{arguments.version} ({arguments.build}) submitted for review ({state}); on sale once approved")


def status(connect, _):
    app = find_app(connect)
    print("versions:")
    for one in find_versions(connect, app)[:5]:
        about = one["attributes"]
        locales = [each["attributes"]["locale"] for each in
                   connect.get(f"/v1/appStoreVersions/{one['id']}/appStoreVersionLocalizations", limit=50)]
        print(f"  {about['versionString']}: {about['appVersionState']}, {about['releaseType']}, {', '.join(sorted(locales))}")
    print("builds (usesNonExemptEncryption is the export compliance answer, None when there is none):")
    for one in connect.get("/v1/builds", **{"filter[app]": app, "sort": "-uploadedDate", "limit": 5}):
        about = one["attributes"]
        print(f"  {about['version']}: {about['processingState']}, "
              f"usesNonExemptEncryption {about.get('usesNonExemptEncryption')}")
    print("encryption declarations:")
    for one in connect.get("/v1/appEncryptionDeclarations", **{"filter[app]": app, "limit": 10}):
        about = one["attributes"]
        print("  " + ", ".join(f"{name} {about.get(name)}" for name in (
            "createdDate", "appEncryptionDeclarationState", "exempt", "containsProprietaryCryptography",
            "containsThirdPartyCryptography", "availableOnFrenchStore")))
    print("review submissions:")
    for one in connect.get("/v1/reviewSubmissions", **{"filter[app]": app, "filter[platform]": "IOS", "limit": 5}):
        print(f"  {one['attributes'].get('submittedDate')}: {one['attributes']['state']}")


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    commands = parser.add_subparsers(dest="command", required=True)
    one = commands.add_parser("submit")
    one.add_argument("version")
    one.add_argument("build")
    one.add_argument("--notes", required=True)
    one.add_argument("--notes-zh", required=True)
    one.set_defaults(run=submit)
    commands.add_parser("status").set_defaults(run=status)
    arguments = parser.parse_args()

    missing = [name for name in ("ASC_KEY_ID", "ASC_ISSUER_ID", "ASC_KEY_P8") if not os.environ.get(name)]
    if missing:
        raise Stop(f"{', '.join(missing)} not set")
    arguments.run(Connect(*(os.environ[name] for name in ("ASC_KEY_ID", "ASC_ISSUER_ID", "ASC_KEY_P8"))), arguments)


if __name__ == "__main__":
    try:
        main()
    except Stop as error:
        print(f"::error::{error}")
        sys.exit(1)
