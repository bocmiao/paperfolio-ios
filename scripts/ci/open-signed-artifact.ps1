param(
    [Parameter(Mandatory)][string]$Envelope,
    [Parameter(Mandatory)][string]$Destination
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Security
$encryptedFile = Get-Item -LiteralPath $Envelope
$envelopeData = [System.Security.Cryptography.Pkcs.EnvelopedCms]::new()
$envelopeData.Decode([IO.File]::ReadAllBytes($encryptedFile.FullName))
# Windows resolves the recipient against certificates in the current user's personal store.
$envelopeData.Decrypt()
$outputPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination)
$stream = [IO.File]::Open($outputPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write)
try {
    $content = $envelopeData.ContentInfo.Content
    $stream.Write($content, 0, $content.Length)
} finally {
    $stream.Dispose()
}
