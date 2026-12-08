param(
    [string] $OutputDirectory = (Join-Path ([IO.Path]::GetTempPath()) "paperfolio-office-samples"),
    [string] $Python = "python"
)
$ErrorActionPreference = "Stop"
$repo = (Resolve-Path (Join-Path $PSScriptRoot "../..")).Path
New-Item -ItemType Directory -Force -Path $OutputDirectory | Out-Null
$output = (Resolve-Path -LiteralPath $OutputDirectory).Path
$executable = Join-Path ([IO.Path]::GetTempPath()) ("paperfolio-office-" + [Guid]::NewGuid() + ".exe")
$files = @(
    "FlatlyCore/Sources/FlatlyCore/Imaging/Rotation.swift",
    "FlatlyCore/Sources/FlatlyCore/OCR/OCRResult.swift",
    "FlatlyCore/Sources/FlatlyCore/OCR/OCRResult+ReadableText.swift",
    "FlatlyApp/Features/OCRText/OCRLineReview.swift",
    "FlatlyApp/Features/Export/ExportFormat.swift",
    "FlatlyApp/Features/Office/OfficeLayout.swift",
    "FlatlyApp/Features/Office/OfficeArchive.swift",
    "FlatlyApp/Features/Office/OfficeWriter.swift",
    "FlatlyApp/Features/Office/OfficePresentation.swift",
    "scripts/office-smoke/OfficeSmoke.swift"
) | ForEach-Object { Join-Path $repo $_ }
& swiftc -swift-version 6 @files -o $executable
if ($LASTEXITCODE) { throw "Swift compilation failed" }
& $executable $output
if ($LASTEXITCODE) { throw "Office smoke test failed" }
& $Python -X utf8 (Join-Path $PSScriptRoot "verify.py") $output
if ($LASTEXITCODE) { throw "Office reader verification failed" }
& $Python -X utf8 (Join-Path $PSScriptRoot "verify_ocr_triggers.py")
if ($LASTEXITCODE) { throw "Unexpected text-recognition trigger" }
