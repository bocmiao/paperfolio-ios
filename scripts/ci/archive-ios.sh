#!/usr/bin/env bash
# Adapted from ios-ship's manual signing and export sequence. See ios-ship-NOTICE.
set -euo pipefail
archive="$RUNNER_TEMP/Paperfolio.xcarchive"
export_dir="$RUNNER_TEMP/paperfolio-export"
options="$RUNNER_TEMP/Paperfolio-ExportOptions.plist"
mkdir -p delivery
python3 - "$options" <<'PY'
import os, plistlib, sys
with open(sys.argv[1], "wb") as f:
    plistlib.dump({
        "method": "app-store-connect",
        "destination": "export",
        "teamID": os.environ["APPLE_TEAM_ID"],
        "signingStyle": "manual",
        "signingCertificate": os.environ["CERT_SHA"],
        "manageAppVersionAndBuildNumber": False,
        "stripSwiftSymbols": True,
        "uploadSymbols": True,
        "provisioningProfiles": {os.environ["BUNDLE_ID_PREFIX"]: os.environ["PROFILE_NAME"]},
    }, f)
PY
xcodegen generate --spec project.archive.yml
xcodebuild archive -project Paperfolio.xcodeproj -scheme FlatlyApp -configuration Release \
    -destination 'generic/platform=iOS' \
    -derivedDataPath "$RUNNER_TEMP/device" -archivePath "$archive" \
    CURRENT_PROJECT_VERSION="$SHIP_BUILD" PAPERFOLIO_SOURCE_REVISION="$GITHUB_SHA" \
    COMPILER_INDEX_STORE_ENABLE=NO > "$RUNNER_TEMP/ship-archive.log" 2>&1 || {
    grep -E 'error:|ARCHIVE FAILED' "$RUNNER_TEMP/ship-archive.log" | tail -40 || true
    exit 1
}
xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$options" \
    -exportPath "$export_dir"
cp "$export_dir/Paperfolio.ipa" delivery/Paperfolio.ipa
verify_dir="$RUNNER_TEMP/paperfolio-signed-check"
ditto -x -k delivery/Paperfolio.ipa "$verify_dir"
app="$verify_dir/Payload/Paperfolio.app"
codesign --verify --deep --strict "$app"
test -s "$app/embedded.mobileprovision"
python3 - "$app/Info.plist" <<'PY'
import hashlib, json, os, plistlib, subprocess, sys
from pathlib import Path
info_path = Path(sys.argv[1])
meta = plistlib.loads(info_path.read_bytes())
signed = plistlib.loads(subprocess.check_output(
    ["/usr/bin/codesign", "-d", "--entitlements", ":-", str(info_path.parent)], stderr=subprocess.DEVNULL))
for setting in ("com.apple.developer.icloud-container-identifiers",
                "com.apple.developer.ubiquity-container-identifiers"):
    if signed.get(setting) != ["iCloud." + os.environ["BUNDLE_ID_PREFIX"]]:
        raise SystemExit("Expected a single app-specific iCloud container")
if signed.get("com.apple.developer.icloud-services") != ["CloudDocuments"]:
    raise SystemExit("Signed app must enable only iCloud Documents")
if meta.get("PaperfolioSourceRevision") != os.environ["GITHUB_SHA"]:
    raise SystemExit("Release must identify its exact corresponding source")
for source, resource in (("LICENSE", "AGPL-3.0.txt"), ("FlatlyApp/Resources/ThirdPartyNotices.txt", "ThirdPartyNotices.txt")):
    if Path(source).read_bytes() != (info_path.parent / resource).read_bytes():
        raise SystemExit("Missing or unexpected license resource")
profile = plistlib.loads(subprocess.check_output(
    ["/usr/bin/security", "cms", "-D", "-i", str(info_path.with_name("embedded.mobileprovision"))]))
if (profile["UUID"], profile["Name"]) != (os.environ["PROFILE_UUID"], os.environ["PROFILE_NAME"]):
    raise SystemExit("Exported IPA contains a different provisioning profile")
expect = {"CFBundleIdentifier":"BUNDLE_ID_PREFIX","CFBundleShortVersionString":"APP_VERSION","CFBundleVersion":"SHIP_BUILD"}
for key, env in expect.items():
    if meta.get(key) != os.environ[env]:
        raise SystemExit(f"Exported IPA has unexpected {key}")
digest = hashlib.sha256(Path("delivery/Paperfolio.ipa").read_bytes()).hexdigest()
Path("delivery/Paperfolio.ipa.sha256").write_text(digest + "  Paperfolio.ipa\n")
Path("delivery/build.json").write_text(json.dumps({"commit":os.environ["GITHUB_SHA"],"bundle_id":meta["CFBundleIdentifier"],
    "version":meta["CFBundleShortVersionString"],"build":meta["CFBundleVersion"],"sha256":digest}, indent=2) + "\n")
with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as f:
    print(f"Signed {meta['CFBundleIdentifier']} {meta['CFBundleShortVersionString']} ({meta['CFBundleVersion']}). SHA-256: \x60{digest}\x60.", file=f)
PY
