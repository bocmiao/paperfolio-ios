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
# XcodeGen rewrites schemes while applying the signing-only overlay. Archive with the tested one.
scheme="Paperfolio.xcodeproj/xcshareddata/xcschemes/FlatlyApp.xcscheme"
install -m 644 "$RUNNER_TEMP/FlatlyApp-tested.xcscheme" "$scheme"
echo "d9ecc8777736dee5569d536778e41e0cb96c8d67658a793868d640ca9f0d00d1  $scheme" | shasum -a 256 -c -
xcodebuild archive -project Paperfolio.xcodeproj -scheme FlatlyApp -configuration Release \
    -destination 'generic/platform=iOS' \
    -derivedDataPath "$RUNNER_TEMP/device" -archivePath "$archive" \
    CURRENT_PROJECT_VERSION="$SHIP_BUILD" COMPILER_INDEX_STORE_ENABLE=NO > "$RUNNER_TEMP/ship-archive.log" 2>&1 || {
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
