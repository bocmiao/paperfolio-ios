"""Keep on-device text recognition out of capture, import, startup, delivery and ordinary exports."""
from pathlib import Path
import re

app = Path(__file__).resolve().parents[2] / "FlatlyApp"
allowed = {
    "extractText": {"Services/DocumentAssembler.swift", "Features/OCRText/OCRTextView.swift"},
    "recognizePendingText": {"Features/Export/ExportService.swift"},
    "recognizeText": {"Services/DocumentAssembler.swift"},
    "TextRecognizer": {"Services/ScanProcessor.swift"},
    "cleanTemporaryExports": {"App/AppServices.swift"},
}
for entry, expected in allowed.items():
    seen = set()
    pattern = re.compile(r"\b" + entry + r"\s*\(")
    for source in app.rglob("*.swift"):
        for line in source.read_text(encoding="utf-8-sig").splitlines():
            code = line.split("//", 1)[0]
            if pattern.search(code) and not re.search(r"\bfunc\s+" + entry + r"\s*\(", code):
                seen.add(source.relative_to(app).as_posix())
    if seen != expected:
        raise SystemExit(f"{entry} changed call sites: expected {sorted(expected)}, found {sorted(seen)}")
print("PASS: the app can reach OCR only through text extraction and the searchable PDF option; root export cleanup is startup-only")
