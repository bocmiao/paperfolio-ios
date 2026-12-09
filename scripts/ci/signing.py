"""macOS signing setup for Paperfolio; adapted from bocmiao/ios-ship (Apache-2.0).
Pinned source and license are listed in scripts/ci/ios-ship-NOTICE.
"""
import base64
import datetime as dt
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import secrets
import shlex
import subprocess
import sys
import uuid

def fail(message):
    raise SystemExit("::error::" + message)

def require(name):
    value = os.environ.get(name)
    if not value:
        fail(f"Missing {name}")
    return value

def append_env(name, value):
    if not value or any(x in value for x in "\r\n"):
        fail("Invalid workflow value for " + name)
    with open(require("GITHUB_ENV"), "a", encoding="utf-8") as f:
        print(f"{name}={value}", file=f)

def metadata():
    text = Path("project.yml").read_text(encoding="utf-8")
    def setting(name, pattern):
        match = re.search(r'^\s*' + name + r':\s*"?(' + pattern + r')"?\s*$', text, re.M)
        if not match:
            fail("Cannot read " + name + " from project.yml")
        return match[1]
    append_env("APP_VERSION", setting("MARKETING_VERSION", r"\d+(?:\.\d+){0,2}"))
    append_env("SHIP_BUILD", os.getenv("REQUESTED_BUILD") or setting("CURRENT_PROJECT_VERSION", r"\d+(?:\.\d+){0,2}"))

def security(*args, output=False, optional=False):
    result = subprocess.run(["/usr/bin/security", *args], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if result.returncode and not optional:
        fail("macOS signing operation failed: " + args[0])
    return result.stdout if output else None

def install_profile(imported, profile_uuid):
    # Xcode 16+ uses UserData; MobileDevice is also searched by older signing tools.
    library = Path.home() / "Library"
    for directory in (library / "Developer/Xcode/UserData/Provisioning Profiles",
                      library / "MobileDevice/Provisioning Profiles"):
        directory.mkdir(parents=True, exist_ok=True)
        path = directory / (profile_uuid + ".mobileprovision")
        try:
            file = path.open("xb")
        except FileExistsError:
            if path.read_bytes() != imported:
                fail("Existing profile with the same UUID has different content")
            continue
        with file:
            info = os.fstat(file.fileno())
            with (job / "installed-profiles.jsonl").open("a", encoding="utf-8") as marker:
                print(json.dumps([str(path), info.st_dev, info.st_ino]), file=marker)
            file.write(imported)

def install():
    team = require("APPLE_TEAM_ID")
    password = require("IOS_CERT_PASSWORD")
    def decode(name):
        try:
            return base64.b64decode("".join(require(name).split()), validate=True)
        except ValueError:
            fail("Invalid base64 for " + name)
    p12.write_bytes(decode("IOS_CERT_P12_BASE64"))
    imported = decode("IOS_PROFILE_BASE64")
    staged = job / "download.mobileprovision"
    staged.write_bytes(imported)
    profile = plistlib.loads(security("cms", "-D", "-i", str(staged), output=True))
    if team not in profile["TeamIdentifier"]:
        fail("Provisioning profile does not belong to APPLE_TEAM_ID")
    entitlements = profile["Entitlements"]
    bundle = require("BUNDLE_ID_PREFIX")
    if entitlements.get("application-identifier") not in {f"{prefix}.{bundle}" for prefix in profile["ApplicationIdentifierPrefix"]}:
        fail("Provisioning profile does not match this explicit Bundle ID")
    if entitlements.get("get-task-allow") or "ProvisionedDevices" in profile or profile.get("ProvisionsAllDevices"):
        fail("An App Store distribution provisioning profile is required")
    for setting in ("com.apple.developer.icloud-container-identifiers",
                    "com.apple.developer.ubiquity-container-identifiers"):
        if "iCloud." + bundle not in entitlements.get(setting, []):
            fail("Regenerate the distribution profile with the app's iCloud Documents container")
    services = entitlements.get("com.apple.developer.icloud-services", [])
    if not ("CloudDocuments" in services or "*" in services):
        fail("Missing iCloud Documents capability in provisioning profile")
    if profile["ExpirationDate"].replace(tzinfo=dt.timezone.utc) <= dt.datetime.now(dt.timezone.utc):
        fail("Provisioning profile expired")
    if os.getenv("IOS_PROFILE_NAME") and profile["Name"] != os.environ["IOS_PROFILE_NAME"]:
        fail("IOS_PROFILE_NAME does not match the embedded profile name")
    profile_uuid = profile["UUID"]
    if str(uuid.UUID(profile_uuid)) != profile_uuid.lower():
        fail("Provisioning profile UUID must be a hyphenated UUID")
    old = shlex.split(security("list-keychains", "-d", "user", output=True).decode())
    (job / "old-keychains.json").write_text(json.dumps(old), encoding="utf-8")
    temporary_password = secrets.token_urlsafe(32)
    security("create-keychain", "-p", temporary_password, str(keychain))
    security("set-keychain-settings", "-lut", "9000", str(keychain))
    security("unlock-keychain", "-p", temporary_password, str(keychain))
    security("import", str(p12), "-k", str(keychain), "-P", password, "-T", "/usr/bin/codesign", "-T", "/usr/bin/security")
    p12.unlink()
    security("set-key-partition-list", "-S", "apple-tool:,apple:", "-s", "-k", temporary_password, str(keychain))
    security("list-keychains", "-d", "user", "-s", str(keychain), *old)
    identities = security("find-identity", "-v", "-p", "codesigning", str(keychain), output=True).decode()
    allowed = {hashlib.sha1(der).hexdigest().upper() for der in profile["DeveloperCertificates"]}
    matching = [digest for digest in re.findall(r'\b([0-9A-F]{40})\s+"(?:Apple Distribution|iPhone Distribution):', identities) if digest in allowed]
    if len(matching) != 1:
        fail("Expected one valid distribution identity whose certificate is included in this profile")
    install_profile(imported, profile_uuid)
    # GitHub prints job environment values beside subsequent steps.
    for value in (profile_uuid, profile_uuid.upper(), profile["Name"], matching[0]):
        print("::add-mask::" + value.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A"))
    append_env("PROFILE_NAME", profile["Name"])
    append_env("PROFILE_UUID", profile_uuid)
    append_env("CERT_SHA", matching[0])
    print("Distribution identity, provisioning profile and Bundle ID match.")

def cleanup():
    if not job.is_dir():
        return
    if (job / "old-keychains.json").is_file():
        old = json.loads((job / "old-keychains.json").read_text())
        if old:
            security("list-keychains", "-d", "user", "-s", *old, optional=True)
    if keychain.exists():
        security("delete-keychain", str(keychain), optional=True)
    marker = job / "installed-profiles.jsonl"
    if marker.is_file():
        for record in marker.read_text(encoding="utf-8").splitlines():
            name, device, inode = json.loads(record)
            path = Path(name)
            if path.exists():
                current = path.lstat()
                if (current.st_dev, current.st_ino) == (device, inode):
                    path.unlink()
    for name in ("signing.p12","download.mobileprovision","old-keychains.json","installed-profiles.jsonl"):
        (job / name).unlink(missing_ok=True)

if __name__ == "__main__":
    os.umask(0o077)
    job = Path(require("RUNNER_TEMP")) / "paperfolio-signing"
    p12, keychain = job / "signing.p12", job / "signing.keychain-db"
    action = sys.argv[1]
    if action == "metadata":
        metadata()
    elif action == "install":
        job.mkdir(mode=0o700, exist_ok=True)
        install()
    elif action == "cleanup":
        cleanup()
    else:
        fail("Unknown signing operation")
