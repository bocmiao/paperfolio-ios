"""Download and integrity checks only. Apple ImageIO and FlatlyCore process the images."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import struct
import subprocess
import time
from urllib.parse import urlsplit

EXPECTED = {"original.png", "enhanced.png"}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def read_manifest(path):
    rows = {}
    seen = set()
    for index, raw in enumerate(path.read_text(encoding="utf-8-sig").splitlines(), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        fields = line.split("\t")
        if not rows and [f.lower() for f in fields[:3]] in (["name", "sha", "url"], ["name", "sha256", "url"]):
            continue
        error = f"Invalid or duplicate sample on line {index}"
        require(len(fields) in (3, 4), error)
        name, digest, url = fields[:3]
        turn = fields[3] if len(fields) == 4 else "0"
        require(turn in {"0", "90", "180", "270"}, error)
        require(re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9_-]{0,79}", name) and name.lower() not in seen, error)
        require(re.fullmatch(r"[A-Fa-f0-9]{64}", digest), error)
        parts = urlsplit(url)
        require(parts.scheme == "https" and parts.hostname and not parts.username and not parts.password
                and not any(c.isspace() for c in url), error)
        rows[name] = (digest.lower(), url, int(turn))
        seen.add(name.lower())
    require(rows, "No document photographs in the manifest")
    return rows


def download(rows, target):
    target.mkdir(parents=True, exist_ok=False)
    turns = {}
    previous_wiki = False
    for index, (name, (expected, url, degrees)) in enumerate(rows.items(), 1):
        path = target / (name + ".sample")
        wikimedia = urlsplit(url).hostname.lower().endswith(".wikimedia.org")
        if wikimedia and previous_wiki:
            time.sleep(3)
        # A single serial download per photo. curl backs off for 429, 5xx and
        # transient timeouts, respecting Retry-After within a bounded retry budget.
        subprocess.run([
            "curl", "--disable", "--fail", "--silent", "--show-error", "--location",
            "--proto", "=https", "--proto-redir", "=https", "--max-redirs", "5", "--globoff",
            "--connect-timeout", "20", "--max-time", "100", "--retry", "6", "--retry-max-time", "240",
            "--retry-connrefused", "--max-filesize", "83886080",
            "--user-agent", "PaperfolioBenchmark/1.1 (https://github.com/bocmiao/paperfolio-ios)",
            "--output", str(path), "--", url,
        ], check=True, timeout=360)
        require(hashlib.sha256(path.read_bytes()).hexdigest() == expected, f"Unexpected SHA-256 for sample {index}")
        previous_wiki = wikimedia
        turns[name] = degrees
    (target / "turns.json").write_text(json.dumps(turns, sort_keys=True), encoding="utf-8")
    print(f"Verified {len(rows)} downloads.")


def compare(rows, root):
    require({f.name for f in root.iterdir()} == {"base", "current"}, "Unexpected comparison directories")
    reference = {}
    for variant in ("base", "current"):
        directory = root / variant
        require({p.name for p in directory.iterdir()} == set(rows), "Missing or additional sample")
        for name, (expected, _, degrees) in rows.items():
            folder = directory / name
            require({p.name for p in folder.iterdir()} == EXPECTED | {"measurements.json"}, "Wrong file set")
            info = json.loads((folder / "measurements.json").read_text(encoding="utf-8"))
            require(info["sourceSHA256"] == expected and set(info["files"]) == EXPECTED, "Input or variant mismatch")
            width, height = info["inputWidth"], info["inputHeight"]
            raw_width, raw_height = info["rawWidth"], info["rawHeight"]
            orientation = info["exifOrientation"]
            require(1 <= orientation <= 8 and info["clockwiseDegrees"] == degrees, "Wrong orientation metadata")
            require(0 < width <= 2300 and 0 < height <= 2300 and min(raw_width, raw_height) > 0, "Invalid dimensions")
            scale = min(1.0, 2300 / max(raw_width, raw_height))
            if (orientation >= 5) != (degrees in {90, 270}):
                raw_width, raw_height = raw_height, raw_width
            require(abs(width - raw_width * scale) <= 2 and abs(height - raw_height * scale) <= 2,
                    "Image dimensions do not match EXIF and manual rotation")
            for filename in sorted(EXPECTED):
                image = (folder / filename).read_bytes()
                item = info["files"][filename]
                require(image[:8] == b"\x89PNG\r\n\x1a\n" and item["bytes"] == len(image)
                        and item["pngSHA256"] == hashlib.sha256(image).hexdigest(), "Damaged PNG")
                require(image[12:16] == b"IHDR" and struct.unpack(">II", image[16:24]) == (width, height)
                        and (item["width"], item["height"]) == (width, height), "Render size mismatch")
                require(re.fullmatch(r"[a-f0-9]{64}", item["decodedSRGBPixelSHA256"]), "Missing pixel checksum")
            original = (width, height, orientation, degrees, info["files"]["original.png"])
            if variant == "base":
                reference[name] = original
            else:
                require(original == reference[name], "Original PNG bytes or decoded pixels differ between engines")
    print(f"Passed {len(rows)} pixel-aligned pairs. Checked {4 * len(rows)} PNG files.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["check", "fetch", "compare"])
    parser.add_argument("directory", nargs="?", type=Path)
    parser.add_argument("--manifest", type=Path, default=Path(__file__).with_name("cn.tsv"))
    args = parser.parse_args()
    entries = read_manifest(args.manifest)
    if args.action == "check":
        print(f"Valid sample count: {len(entries)}")
    elif args.directory is None:
        parser.error("Provide a directory for fetch or compare")
    elif args.action == "fetch":
        download(entries, args.directory)
    else:
        compare(entries, args.directory)
