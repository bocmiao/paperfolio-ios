"""Verify Apple test evidence and stage the exact tested scheme used for a recovery archive."""
import argparse
import hashlib
import io
import json
from pathlib import Path
import plistlib
import subprocess
import zipfile


REPO = "bocmiao/paperfolio-ios"
REPO_ID = 1487262647
RUN_ID = 48081037712
ATTEMPT = 1
ARTIFACT_ID = 16179899193
ARTIFACT_SHA = "32d109eb8f6aa8eafe89d4e255a7cd58e24711e98593b7387842299e0ec4e62b"
TESTED = "2cdaea8df4553d286ec40bcb5a8166b794dc8195"
SIGNING_REVIEW = "a7d9ea36b47b5e35b46d117ed5e5f00cd56d50cb"
IPA_SHA = "d767c52508749aff7fc810d91969b1442183c3dd4d10ecbf5fac6bd0d0e71cbe"
SCHEME_SHA = "d9ecc8777736dee5569d536778e41e0cb96c8d67658a793868d640ca9f0d00d1"
RECOVERY_FILES = {
    ".github/workflows/ios.yml",
    "scripts/ci/archive-ios.sh",
    "scripts/ci/verify-apple-evidence.py",
}
REVIEWED_DIFF = {
    ".github/actions/verify-ios/action.yml", ".github/workflows/diagnose-pdf.yml",
    ".github/workflows/ios.yml", ".github/workflows/verify-ios.yml", "README.md",
    "project.archive.yml", "scripts/ci/archive-ios.sh", "scripts/ci/open-signed-artifact.ps1",
    "scripts/ci/public-evidence.py", "scripts/ci/signing.py",
}


def require(condition, label):
    if not condition:
        raise SystemExit(f"Evidence rejected: {label}")


def api(path):
    return json.loads(subprocess.check_output(["gh", "api", f"repos/{REPO}/{path}"]))


def check_origin():
    origin = api(f"actions/runs/{RUN_ID}/attempts/{ATTEMPT}")
    require(origin["id"] == RUN_ID and origin["head_sha"] == TESTED, "source run and commit")
    require(origin["run_attempt"] == ATTEMPT and origin["event"] == "workflow_dispatch", "attempt and event")
    require(origin["path"] == ".github/workflows/ios.yml" and origin["head_branch"] == "pdf-structure-validation", "workflow and branch")
    require(origin["repository"]["id"] == origin["head_repository"]["id"] == REPO_ID, "repository origin")
    artifact = api(f"actions/artifacts/{ARTIFACT_ID}")
    require(artifact["workflow_run"]["id"] == RUN_ID, "artifact run")
    require(artifact["name"] == f"paperfolio-verify-{RUN_ID}-{ATTEMPT}", "artifact name")
    require(artifact["digest"] == f"sha256:{ARTIFACT_SHA}" and not artifact["expired"], "artifact digest/retention")


def check_tree(repo, target):
    def git(*args):
        return subprocess.check_output(["git", "-C", str(repo), *args])

    target = git("rev-parse", "--verify", f"{target}^{{commit}}").decode().strip()
    git("diff", "--quiet", TESTED, target, "--", "FlatlyApp", "FlatlyCore", "FlatlyUITests", "AppTests", "TestFixtures",
        "Paperfolio.xcodeproj", "project.yml", "scripts/generate-project.sh", "fastlane", "Gemfile")
    def differences(before, after):
        return set(filter(None, git("diff", "--no-renames", "--name-only", "-z", before, after).decode().split("\0")))
    require(differences(TESTED, SIGNING_REVIEW) == REVIEWED_DIFF, "tested tree versus audited signing changes")
    # All ten changes from the tested commit to SIGNING_REVIEW were reviewed.
    # Compare the entire later tree to that approved snapshot. Future release code,
    # test selectors, scripts, signing overlays and package changes all invalidate it.
    changed = differences(SIGNING_REVIEW, target)
    require(changed <= RECOVERY_FILES, f"unreviewed changed paths: {sorted(changed - RECOVERY_FILES)}")
    require(git("rev-parse", f"{target}:scripts/ci/archive-ios.sh").decode().strip() == "6feaee9c5aa027e869fe8a8a0e2481fc95256f6c",
            "reviewed archive script with tested-scheme installation")
    return target


def check_bundle(path, generated_project, scheme_output):
    with path.open("rb") as f:
        digest = hashlib.sha256()
        for block in iter(lambda: f.read(1024 * 1024), b""):
            digest.update(block)
        require(digest.hexdigest() == ARTIFACT_SHA, "raw ZIP bytes")
    with zipfile.ZipFile(path) as evidence:
        summary = json.loads(evidence.read("simulator-summary.json"))
        require(summary["result"] == "Passed" and summary["totalTestCount"] == summary["passedTests"] == 300, "simulator tests")
        require(summary["failedTests"] == summary["skippedTests"] == 0, "simulator failures/skips")
        require(b"** TEST SUCCEEDED **" in evidence.read("simulator-tests.log"), "simulator command")
        require(b"Test run with 276 tests in 46 suites passed" in evidence.read("core-tests.log"), "core tests")
        require(b"** BUILD SUCCEEDED **" in evidence.read("device-build.log"), "generic iPhone compilation")
        require(evidence.read("xcode.txt").decode().splitlines() == ["Xcode 26.6", "Build version 17F113"], "Xcode")
        ipa = evidence.read("Paperfolio-unsigned.ipa")
        require(hashlib.sha256(ipa).hexdigest() == IPA_SHA, "device IPA digest")
        with zipfile.ZipFile(io.BytesIO(ipa)) as app:
            info = plistlib.loads(app.read("Payload/Paperfolio.app/Info.plist"))
            require(info["CFBundleIdentifier"] == "app.paperfolio.scanner" and info["CFBundleShortVersionString"] == "1.0.0", "device app identity")
            require(info["DTSDKBuild"] == "23F81a" and info["DTPlatformName"] == "iphoneos", "device SDK")
        if generated_project:
            with zipfile.ZipFile(io.BytesIO(evidence.read("Paperfolio-xcodeproj.zip"))) as archived:
                require((generated_project / "project.pbxproj").read_bytes() == archived.read("Paperfolio.xcodeproj/project.pbxproj"), "generated project.pbxproj")
                scheme = archived.read("Paperfolio.xcodeproj/xcshareddata/xcschemes/FlatlyApp.xcscheme")
                require(hashlib.sha256(scheme).hexdigest() == SCHEME_SHA, "tested FlatlyApp scheme digest")
                scheme_output.write_bytes(scheme)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--repo", required=True, type=Path)
    parser.add_argument("--target", default="HEAD")
    parser.add_argument("--artifact", required=True, type=Path)
    parser.add_argument("--generated-project", type=Path, help="Fresh default generated project, before the signing overlay")
    parser.add_argument("--stage-archive-scheme", type=Path, help="Save the tested FlatlyApp scheme for signed archiving")
    args = parser.parse_args()
    require(bool(args.generated_project) == bool(args.stage_archive_scheme), "supply the generated project and scheme output together")
    check_origin()
    target = check_tree(args.repo, args.target)
    check_bundle(args.artifact, args.generated_project, args.stage_archive_scheme)
    print(json.dumps({"target": target, "verified": TESTED, "run": RUN_ID, "attempt": ATTEMPT,
                      "artifact": ARTIFACT_ID, "artifact_sha256": ARTIFACT_SHA, "device_ipa_sha256": IPA_SHA,
                      "ios_passed": 300, "macos_passed": 276, "xcode": "26.6 (17F113)", "iphoneos_sdk": "23F81a"}))
