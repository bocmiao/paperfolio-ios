"""Publish test counts, deliberate demo screenshots, synthetic PDF fixtures and the tracked public project."""
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys


def export_public_evidence(source, destination):
    destination.mkdir(parents=True, exist_ok=True)
    fields = ("result", "totalTestCount", "passedTests", "failedTests", "skippedTests", "expectedFailures")
    for name in ("simulator-summary.json", "summary.json"):
        path = source / name
        if path.is_file() and path.stat().st_size:
            raw = json.loads(path.read_text(encoding="utf-8"))
            counts = {key: raw[key] for key in fields if key in raw}
            (destination / name).write_text(json.dumps(counts, indent=2) + "\n", encoding="utf-8")

    for folder in (source / "screens", source / "attachments"):
        manifest = folder / "manifest.json"
        if not manifest.is_file():
            continue
        for test in json.loads(manifest.read_text(encoding="utf-8")):
            identifier = test["testIdentifier"]
            for attachment in test["attachments"]:
                name = attachment["suggestedHumanReadableName"]
                file = attachment["exportedFileName"]
                if Path(file).name != file or (folder / file).is_symlink():
                    continue
                if identifier.startswith("PaperfolioWorkflowTests/"):
                    match = re.fullmatch(r"(\d{2}-[\w-]+)_\d+_[\da-fA-F-]+\.png", name)
                    kind, extension = "screens", ".png"
                elif identifier == "PDFBindingTests/testReorderingNativePDFPreservesUnicodeTextAndRotation()":
                    match = re.fullmatch(r"(binding-(?:source|control|output|staged))_\d+_[\da-fA-F-]+\.pdf", name)
                    kind, extension = "fixtures", ".pdf"
                else:
                    continue
                if match and Path(file).suffix.lower() == extension:
                    target = destination / kind
                    target.mkdir(exist_ok=True)
                    shutil.copyfile(folder / file, target / (match[1] + extension))

    # The checkout's committed project is already public. A generated archive may contain signing data.
    subprocess.run(["git", "archive", "--format=zip", "--output", str(destination / "Paperfolio-tracked-xcodeproj.zip"),
                    "HEAD", "Paperfolio.xcodeproj"], check=True)


if __name__ == "__main__":
    export_public_evidence(Path(sys.argv[1]), Path(sys.argv[2]))
