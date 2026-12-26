# Stage only the built app and its runtime, never an installed user's files.
param(
    [Parameter(Mandatory)][ValidatePattern('^[a-zA-Z0-9-]+$')][string]$Release,
    [string]$BuildDirectory = 'build/windows/x64/runner/Release',
    [string]$Redist,
    [switch]$IncludeZip
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$source = Join-Path $root $BuildDirectory
$version = (Get-Item -LiteralPath (Join-Path $source 'd8sleep.exe')).VersionInfo.ProductVersion
if ($version -notmatch '\+(\d+)$') { throw "Missing Flutter build number in $version" }
$number = '{0:D3}' -f [int]$Matches[1]
if ($Release -match '^(\d+)-(.+)$') {
    if ($Matches[1] -ne $number) { throw "Release $Release conflicts with built version $version" }
    $Release = $Matches[2]
}
$Release = "$number-$Release"
$destination = Join-Path $root "releases/$Release"
if (Test-Path -LiteralPath $destination) { throw 'Use a new release number. Existing releases are preserved.' }
if (!$Redist) {
    $Redist = Get-ChildItem -Path "$env:ProgramFiles/Microsoft Visual Studio/2022/*/VC/Redist/MSVC/*/x64/Microsoft.VC143.CRT" -Directory |
        Sort-Object FullName -Descending | Select-Object -First 1 -ExpandProperty FullName
}
if (!$Redist) { throw 'Specify the MSVC x64 CRT directory with -Redist.' }
$required = @('d8sleep.exe', 'runtime/flutter_windows.dll', 'runtime/d8sleep_core.dll',
    'runtime/url_launcher_windows_plugin.dll', 'runtime/app.so', 'runtime/icudtl.dat', 'runtime/flutter_assets/AssetManifest.bin')
$stage = Join-Path $root "build/packages/$Release"
if (Test-Path -LiteralPath $stage) { throw 'Staging folder already exists.' }
New-Item -ItemType Directory -Path "$stage/data", "$stage/runtime" | Out-Null
foreach ($item in $required) {
    if (!(Test-Path -LiteralPath (Join-Path $source $item) -PathType Leaf)) { throw "Missing runtime file $item" }
    if ($item -notlike 'runtime/flutter_assets/*') {
        Copy-Item -LiteralPath (Join-Path $source $item) -Destination (Join-Path $stage $item)
    }
}
Copy-Item -LiteralPath "$source/runtime/flutter_assets" -Destination "$stage/runtime" -Recurse
foreach ($dll in 'vcruntime140.dll','vcruntime140_1.dll','msvcp140.dll') {
    Copy-Item -LiteralPath (Join-Path $Redist $dll) -Destination "$stage/runtime"
}
# Users merge the entire release into an existing portable installation.
# The app supplies defaults in memory until the user saves preferences.
$files = Get-ChildItem -LiteralPath $stage -Recurse -File -Force
foreach ($file in $files) {
    $relative = [IO.Path]::GetRelativePath($stage, $file.FullName).Replace('\','/')
    if ($relative -match '(^|/)(config\.jsonc|\.env|secrets|sessions|credentials|session\.enc)(/|$)' -or $relative -like 'data/*') {
        throw 'User settings and private data cannot be packaged.'
    }
}
New-Item -ItemType Directory -Path $destination | Out-Null
if ($IncludeZip) {
    $zip = Join-Path $destination "d8sleep-windows-x64-$Release.zip"
    [IO.Compression.ZipFile]::CreateFromDirectory($stage, $zip)
    [IO.Compression.ZipFile]::ExtractToDirectory($zip, $destination)
} else {
    Get-ChildItem -LiteralPath $stage -Force | Copy-Item -Destination $destination -Recurse -Force
}
foreach ($file in $files) {
    $copy = Join-Path $destination ([IO.Path]::GetRelativePath($stage,$file.FullName))
    if ((Get-FileHash -LiteralPath $file.FullName).Hash -ne (Get-FileHash -LiteralPath $copy).Hash) {
        throw 'Release file failed verification.'
    }
}
if ($IncludeZip) { Write-Output $zip } else { Write-Output $destination }
