"""Download and integrity checks only. Apple ImageIO and FlatlyCore process the images."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import struct
import subprocess
from urllib.parse import urlsplit

EXPECTED = {
    "original.png", "color.png", "enhanceAndSharpen.png", "lightText.png",
    "shadowsBrightness.png", "grayscale.png", "mixed-original.png", "mixed-enhanceAndSharpen.png",
}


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
        if not rows and [f.lower() for f in fields] in (["name", "sha", "url"], ["name", "sha256", "url"]):
            continue
        error = f"Invalid or duplicate sample on line {index}"
        require(len(fields) == 3, error)
        name, digest, url = fields
        require(re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9_-]{0,79}", name) and name.lower() not in seen, error)
        require(re.fullmatch(r"[A-Fa-f0-9]{64}", digest), error)
        parts = urlsplit(url)
        require(parts.scheme == "https" and parts.hostname and not parts.username and not parts.password
                and not any(c.isspace() for c in url), error)
        rows[name] = (digest.lower(), url)
        seen.add(name.lower())
    require(rows, "No portrait samples in the manifest")
    return rows


def download(rows, target):
    target.mkdir(parents=True, exist_ok=False)
    for index, (name, (expected, url)) in enumerate(rows.items(), 1):
        path = target / (name + ".sample")
        subprocess.run([
            "curl", "--disable", "--fail", "--silent", "--show-error", "--location",
            "--proto", "=https", "--proto-redir", "=https", "--max-redirs", "5", "--globoff",
            "--connect-timeout", "15", "--max-time", "90", "--retry", "3", "--max-filesize", "52428800",
            "--user-agent", "PaperfolioBenchmark/1.0 (https://github.com/bocmiao/paperfolio-ios)",
            "--output", str(path), "--", url,
        ], check=True)
        require(hashlib.sha256(path.read_bytes()).hexdigest() == expected, f"Unexpected SHA-256 for sample {index}")
    print(f"Verified {len(rows)} downloads.")


def compare(rows, root):
    require({f.name for f in root.iterdir()} == {"base", "current"}, "Unexpected comparison directories")
    reference = {}
    for variant in ("base", "current"):
        directory = root / variant
        require({p.name for p in directory.iterdir()} == set(rows), "Missing or additional sample")
        for name, (expected, _) in rows.items():
            folder = directory / name
            require({p.name for p in folder.iterdir()} == EXPECTED | {"measurements.json"}, "Wrong file set")
            info = json.loads((folder / "measurements.json").read_text(encoding="utf-8"))
            require(info["sourceSHA256"] == expected and set(info["files"]) == EXPECTED, "Input or variant mismatch")
            width, height = info["inputWidth"], info["inputHeight"]
            require(0 < width <= 1100 and 0 < height <= 1100, "Invalid portrait dimensions")
            for filename in sorted(EXPECTED):
                image = (folder / filename).read_bytes()
                item = info["files"][filename]
                require(image[:8] == b"\x89PNG\r\n\x1a\n" and item["bytes"] == len(image)
                        and item["pngSHA256"] == hashlib.sha256(image).hexdigest(), "Damaged PNG")
                size = (1100, 780) if filename.startswith("mixed-") else (width, height)
                require(image[12:16] == b"IHDR" and struct.unpack(">II", image[16:24]) == size
                        and (item["width"], item["height"]) == size, "Render size mismatch")
                require(re.fullmatch(r"[a-f0-9]{64}", item["decodedSRGBPixelSHA256"]), "Missing pixel checksum")
            inputs = (width, height, info["mixedRegions"],
                      info["files"]["original.png"]["decodedSRGBPixelSHA256"],
                      info["files"]["mixed-original.png"]["decodedSRGBPixelSHA256"])
            if variant == "base":
                reference[name] = inputs
            else:
                require(inputs == reference[name], "Decoded portrait or mixed-page input differs between engines")
    print(f"Matched {len(rows)} pairs of original and mixed-page inputs. Checked {16 * len(rows)} PNG files.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["check", "fetch", "compare"])
    parser.add_argument("directory", nargs="?", type=Path)
    parser.add_argument("--manifest", type=Path, default=Path(__file__).with_name("samples.tsv"))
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
