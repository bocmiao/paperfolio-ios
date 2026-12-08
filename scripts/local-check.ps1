$ErrorActionPreference = 'Stop'
$root = (Get-Item -LiteralPath (Join-Path $PSScriptRoot '..')).FullName
Push-Location -LiteralPath $root
try {
    foreach ($module in @('FlatlyApp', 'FlatlyUITests', 'AppTests', 'FlatlyCore/Sources', 'FlatlyCore/Tests')) {
        $sources = @(Get-ChildItem -LiteralPath $module -Recurse -Filter '*.swift' -File | ForEach-Object FullName)
        & swiftc -frontend -parse @sources
        if ($LASTEXITCODE -ne 0) { throw "Swift parse failed for $module." }
        Write-Output "Swift syntax OK: $module ($($sources.Count) files)"
    }
    $catalog = Get-Content -LiteralPath 'FlatlyApp/Resources/Localizable.xcstrings' -Raw | ConvertFrom-Json -AsHashtable
    $missing = @($catalog.strings.GetEnumerator() | Where-Object { -not $_.Value.localizations['zh-Hans'] })
    if ($missing.Count) { throw "Missing Chinese translations: $($missing.Count)" }
    foreach ($file in @('FlatlyApp/Info.plist', 'FlatlyApp/Resources/PrivacyInfo.xcprivacy')) {
        $plist = [xml](Get-Content -LiteralPath $file -Raw)
        if (-not $plist.plist.dict) { throw "Invalid plist: $file" }
    }
    $work = Join-Path ([IO.Path]::GetTempPath()) ('paperfolio-verify-' + [Guid]::NewGuid().ToString('N'))
    [void](New-Item -ItemType Directory -Path $work)
    $exe = Join-Path $work 'portable.exe'
    & swiftc -swift-version 6 'FlatlyCore/Sources/FlatlyCore/Export/PDFPageSelection.swift' 'FlatlyCore/Sources/FlatlyCore/OCR/ReceiptFields.swift' 'FlatlyCore/Sources/FlatlyCore/Library/DocumentTags.swift' 'scripts/check-portable/main.swift' -o $exe
    if ($LASTEXITCODE -ne 0) { throw 'Portable Swift compilation failed.' }
    & $exe
    if ($LASTEXITCODE -ne 0) { throw 'Portable regression checks failed.' }
    Write-Output "Validated $($catalog.strings.Count) localized entries; independent native Swift checks passed."
} finally { Pop-Location }
