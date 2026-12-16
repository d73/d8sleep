# Run after building the Windows x64 release and adding the VC runtime DLLs.
param([Parameter(Mandatory)][ValidatePattern('^[0-9]{3,}-[a-zA-Z0-9-]+$')][string]$Release)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$source = Join-Path $root 'build/windows/x64/runner/Release'
$destination = Join-Path $root "releases/$Release"
if (Test-Path -LiteralPath $destination) { throw 'Use a new release number. Existing releases are preserved.' }
$required = @('d8sleep.exe', 'flutter_windows.dll', 'vcruntime140.dll', 'vcruntime140_1.dll',
    'msvcp140.dll', 'data/app.so', 'data/icudtl.dat', 'data/flutter_assets/AssetManifest.bin')
foreach ($item in $required) {
    if (!(Test-Path -LiteralPath (Join-Path $source $item) -PathType Leaf)) { throw "Missing runtime file $item" }
}
$files = Get-ChildItem -LiteralPath $source -Recurse -File -Force
foreach ($file in $files) {
    $relative = [IO.Path]::GetRelativePath($source, $file.FullName).Replace('\','/')
    if ($relative -notin $required -and $relative -notlike 'data/flutter_assets/*') { throw "Unexpected build file $relative" }
    if ($relative -match '(^|/)(\.env|secrets|sessions|credentials)(/|$)') { throw 'Private files cannot be packaged.' }
}
New-Item -ItemType Directory -Path $destination | Out-Null
$zip = Join-Path $destination "d8sleep-windows-x64-$Release.zip"
[IO.Compression.ZipFile]::CreateFromDirectory($source, $zip)
[IO.Compression.ZipFile]::ExtractToDirectory($zip, $destination)
foreach ($file in $files) {
    $copy = Join-Path $destination ([IO.Path]::GetRelativePath($source,$file.FullName))
    if ((Get-FileHash -LiteralPath $file.FullName).Hash -ne (Get-FileHash -LiteralPath $copy).Hash) {
        throw 'Extracted file failed verification.'
    }
}
Write-Output $zip
