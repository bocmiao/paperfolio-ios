#!/usr/bin/env python3
"""Rebuild the offline pdf-lib source bundle, verify it, or export a committed Paperfolio source release.
Only Python 3.10+ is required for verification/fetch. Packing also requires Git.
No npm scripts are executed. Never packages the working tree or local signing material.
"""
from __future__ import annotations
import argparse
import base64
import hashlib
import io
import json
from pathlib import Path, PurePosixPath
import re
import shutil
import subprocess
import tarfile
import tempfile
import urllib.request
import zipfile

ROOT = Path(__file__).resolve().parents[1]
LOCK = "LICENSES/source-lock.json"
BUNDLE = "LICENSES/pdf-lib-1.17.1-source.zip"
JS = "FlatlyCore/Sources/FlatlyCore/PDFBindingResources/pdf-lib.min.js"
AGPL = "0d96a4ff68ad6d4b6f1f30f713b18d5184912ba8dd389f86aa7710db079abcb0"
MIT = "67d42befcade96fe8a1f2032c3a37785b07a2c38bc93a2fcf09ea064bdc9e570"
MAX_DOWNLOAD = 16 * 1024 * 1024


def require(test, reason):
    if not test:
        raise ValueError(reason)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def read_input(filename, pin, cache):
    local = cache / filename if cache else None
    if local and local.exists():
        data = local.read_bytes()
    else:
        url = pin["url"]
        require(url.startswith("https://"), "An HTTPS source is required")
        req = urllib.request.Request(url, headers={"User-Agent": "Paperfolio-Sources/1.0"})
        with urllib.request.urlopen(req, timeout=90) as response:
            data = response.read(MAX_DOWNLOAD + 1)
    require(len(data) <= MAX_DOWNLOAD and digest(data) == pin["sha256"], "Hash mismatch: " + filename)
    if filename == "pdf-lib.tgz":
        sri = "sha512-" + base64.b64encode(hashlib.sha512(data).digest()).decode()
        require(sri == pin["integrity"], "npm integrity mismatch: " + filename)
    if local and not local.exists():
        local.parent.mkdir(parents=True, exist_ok=True)
        local.write_bytes(data)
    return data


def archive_members(blob):
    """Read files directly rather than extracting paths or links to the filesystem."""
    with tarfile.open(fileobj=io.BytesIO(blob), mode="r:gz") as archive:
        for member in archive:
            if member.isdir():
                continue
            parts = PurePosixPath(member.name).parts
            require(member.isfile() and len(parts) >= 2 and not member.name.startswith("/")
                    and "\\" not in member.name and ".." not in parts, "Unexpected archive member")
            yield "/".join(parts[1:]), archive.extractfile(member).read()


def build_bundle(lock, cache):
    files = {}
    for filename, pin in lock["inputs"].items():
        blob = read_input(filename, pin, cache)
        if filename.startswith("pdf-") and filename.endswith((".js", ".json")):
            files["pdf-lib/" + filename[4:]] = blob
            continue
        members = dict(archive_members(blob))
        pkg = json.loads(members["package.json"])
        if filename == "pdf-lib.tgz":
            require(pkg["name"] == "pdf-lib" and pkg["version"] == lock["pdfLibVersion"], "Wrong pdf-lib version")
            require(digest(members["dist/pdf-lib.min.js"]) == lock["packagedJS"], "Unexpected npm build")
            for name, data in members.items():
                if name.startswith("src/") or name in ("package.json", "LICENSE.md", "README.md", "yarn.lock"):
                    files["pdf-lib/" + name] = data
        else:
            require(pkg["name"] == pin["name"] and pkg["version"] == pin["version"], "Wrong runtime package: " + filename)
            prefix = "dependencies/" + pkg["name"] + "-" + pkg["version"] + "/"
            for name, data in members.items():
                # Keep all build inputs and notices, including the AFM set and Adobe's MustRead.
                if name.split("/")[0] not in (".github", ".gitignore", "benchmark", "test", "dist", "examples"):
                    files[prefix + name] = data
    for pin in lock["inputs"].values():
        if "name" in pin:
            require(pin["integrity"].encode() in files["pdf-lib/yarn.lock"], "Missing lock entry: " + pin["name"])
    target = io.BytesIO()
    # Fixed metadata, file order and no DEFLATE to stay identical across zlib versions.
    with zipfile.ZipFile(target, "w") as out:
        for name, contents in sorted(files.items()):
            info = zipfile.ZipInfo(name, date_time=(2021, 1, 1, 0, 0, 0))
            info.create_system = 3
            info.external_attr = 0o100644 << 16
            out.writestr(info, contents)
    return target.getvalue()


def verify_bundle(blob, lock):
    require(digest(blob) == lock["sourceZipSHA256"], "Unexpected offline bundle SHA-256")
    with zipfile.ZipFile(io.BytesIO(blob)) as z:
        require(z.testzip() is None, "Invalid source ZIP")
        names = set(z.namelist())
        for path in ("pdf-lib/rollup.config.js", "pdf-lib/tsconfig.json", "pdf-lib/yarn.lock",
                     "pdf-lib/src/index.ts", "pdf-lib/src/api/PDFDocument.ts", "pdf-lib/LICENSE.md",
                     "dependencies/@pdf-lib/standard-fonts-1.0.0/font_metrics/MustRead.html",
                     "dependencies/@pdf-lib/standard-fonts-1.0.0/Makefile.js",
                     "dependencies/@pdf-lib/upng-1.0.1/UPNG.js", "dependencies/@pdf-lib/upng-1.0.1/rollup.config.js",
                     "dependencies/pako-1.0.10/Makefile", "dependencies/pako-1.0.11/Makefile",
                     "dependencies/tslib-1.11.1/CopyrightNotice.txt"):
            require(path in names, "Missing " + path)
        require(sum(p.startswith("pdf-lib/src/") for p in names) == 139, "Missing pdf-lib sources")
        require(sum(p.endswith(".afm") for p in names) == 14, "Incomplete font metrics")
        print(f"Verified {len(names)} source files, SHA-256 {digest(blob)}")


def verify(read):
    lock = json.loads(read(LOCK))
    require(lock["schema"] == 1, "Unknown source lock")
    for name, expected in (("LICENSE", AGPL), ("FlatlyApp/Resources/AGPL-3.0.txt", AGPL), ("LICENSES/MIT.txt", MIT)):
        require(digest(read(name).replace(b"\r\n", b"\n")) == expected, "Unexpected licence: " + name)
    require(digest(read(JS)) == lock["packagedJS"], "Bundled pdf-lib differs from the locked release")
    verify_bundle(read(BUNDLE), lock)
    official = read("LICENSES/Official-Distribution.md").decode("utf8").replace("\r\n", "\n").strip()
    notice = read("FlatlyApp/Resources/ThirdPartyNotices.txt").decode("utf8").replace("\r\n", "\n")
    require(official and re.sub(r"^#{1,2} ", "", official, flags=re.M) in notice,
            "Official distribution terms missing or stale in the in-app notice")
    require(read("LICENSES/MIT.txt").decode("utf8").replace("\r\n", "\n").strip() in notice,
            "Historical MIT notice missing or stale in the app")
    for name in ("README.md", "CONTRIBUTING.md", "LICENSES/README.md", "project.yml", "project.archive.yml",
                 "Config/Paperfolio.entitlements", "FlatlyApp/Info.plist", "Paperfolio.xcodeproj/project.pbxproj",
                 "FlatlyApp/Resources/ThirdPartyNotices.txt", "FlatlyCore/Package.swift", "scripts/generate-project.sh",
                 "scripts/ci/ios-ship-NOTICE", "scripts/ci/ios-ship-LICENSE", "scripts/ci/archive-ios.sh",
                 "scripts/corresponding-source.py", "FlatlyCore/Sources/FlatlyCore/PDFBindingResources/SOURCE.txt",
                 "FlatlyCore/Sources/FlatlyCore/PDFBindingResources/StructuralPDF.js",
                 "FlatlyCore/Sources/FlatlyCore/PDFBindingResources/LICENSES.txt"):
        require(bool(read(name)), "Missing release component: " + name)


def pack(ref, dest):
    def git(*args):
        return subprocess.check_output(["git", "-C", str(ROOT), *args])
    commit = git("rev-parse", "--verify", "--end-of-options", ref + "^{commit}").decode("ascii").strip()
    require(re.fullmatch("[0-9a-f]{40,64}", commit), "Unresolved Git object")
    require(not dest.exists(), "Output already exists, choose a new path")
    entries = git("ls-tree", "-r", "-z", commit).split(b"\0")
    require(not any(r.startswith(b"160000 ") for r in entries), "Expand submodules before releasing")
    paths = {e.split(b"\t", 1)[1].decode("utf8") for e in entries if e}
    require(not any(s.lower().endswith((".p8", ".p12", ".mobileprovision", ".ipa")) for s in paths),
            "Signing or binary artifacts are not source")
    prefix = "Paperfolio-iOS/"
    with tempfile.TemporaryDirectory() as temp:
        archive = Path(temp) / "source.zip"
        # Git applies checkout conversion during archive, including for old commits
        # predating our byte-preserving .gitattributes. Never normalize a hash input.
        git("-c", "core.autocrlf=false", "-c", "core.eol=lf", "archive",
            "--format=zip", "--prefix=" + prefix, "--output=" + str(archive), commit)
        with zipfile.ZipFile(archive) as z:
            require(z.testzip() is None and z.comment.decode("ascii") == commit, "Archive identity mismatch")
            require({e.filename[len(prefix):] for e in z.infolist() if not e.is_dir()} == paths,
                    "Some tracked files were excluded from the export")
            require(z.read(prefix + JS) == git("cat-file", "blob", commit + ":" + JS),
                    "Archive changed the committed pdf-lib bytes")
            verify(lambda name: z.read(prefix + name))
        dest.parent.mkdir(parents=True, exist_ok=True)
        with archive.open("rb") as src, dest.open("xb") as dst:
            shutil.copyfileobj(src, dst)
    print(f"Commit {commit}, {len(paths)} files, SHA-256 {digest(dest.read_bytes())}  {dest}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    cmds = parser.add_subparsers(dest="action", required=True)
    fetch = cmds.add_parser("fetch", help="Verify pinned upstream archives and recreate the offline ZIP")
    fetch.add_argument("--cache", type=Path, help="Optional directory storing verified upstream inputs")
    fetch.add_argument("--output", type=Path, default=ROOT / BUNDLE, help="Never replaces unrelated content")
    cmds.add_parser("verify", help="Check the current source tree offline")
    release = cmds.add_parser("pack", help="Export a committed revision, including all corresponding sources")
    release.add_argument("--ref", default="HEAD")
    release.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    if args.action == "fetch":
        lock = json.loads((ROOT / LOCK).read_bytes())
        data = build_bundle(lock, args.cache)
        verify_bundle(data, lock)
        if args.output.exists():
            require(args.output.read_bytes() == data, "Existing output differs, choose a new file")
        else:
            args.output.parent.mkdir(parents=True, exist_ok=True)
            with args.output.open("xb") as f:
                f.write(data)
    elif args.action == "pack":
        pack(args.ref, args.output)
    else:
        verify(lambda path: (ROOT / path).read_bytes())


if __name__ == "__main__":
    main()
