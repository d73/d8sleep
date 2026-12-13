param(
    [Parameter(Mandatory=$true)][string]$OutputDirectory
)
$ErrorActionPreference = 'Stop'
$toolset = '14.44.35207'
$sdk = '10.0.26100.0'
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
$visualStudio = & $vswhere -latest -products '*' -version '[17.14,17.15)' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if ($LASTEXITCODE -ne 0 -or -not $visualStudio) { throw 'Install Visual Studio 2022 17.14 with the x64 C++ build tools.' }
$tools = Join-Path $visualStudio "VC\Tools\MSVC\$toolset"
$kit = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10'
$compiler = Join-Path $tools 'bin\Hostx64\x64\cl.exe'
$source = Join-Path $PSScriptRoot 'native-launcher\splash.cpp'
if (-not (Test-Path -LiteralPath $compiler -PathType Leaf)) { throw "Install MSVC $toolset." }
if (-not (Test-Path -LiteralPath (Join-Path $kit "Lib\$sdk\um\x64\user32.lib") -PathType Leaf)) {
    throw "Install Windows SDK $sdk."
}

[void][IO.Directory]::CreateDirectory([IO.Path]::GetFullPath($OutputDirectory))
$directory = (Resolve-Path -LiteralPath $OutputDirectory).Path
$binary = Join-Path $directory 'd8sleep-splash.exe'
$object = Join-Path $directory 'd8sleep-splash.obj'
$command = [Diagnostics.ProcessStartInfo]::new()
$command.FileName = $compiler
$command.Arguments = '/nologo /std:c++17 /EHsc /utf-8 /MT /O2 /W4 /WX /DUNICODE /D_UNICODE "' + $source +
    '" /Fo"' + $object + '" /Fe"' + $binary +
    '" /link /SUBSYSTEM:WINDOWS /MACHINE:X64 /INCREMENTAL:NO /Brepro user32.lib gdi32.lib shell32.lib advapi32.lib'
$command.WorkingDirectory = $directory
$command.UseShellExecute = $false
$command.CreateNoWindow = $true
$command.EnvironmentVariables['INCLUDE'] = (Join-Path $tools 'include') + ';' +
    (Join-Path $kit "Include\$sdk\ucrt") + ';' + (Join-Path $kit "Include\$sdk\shared") + ';' +
    (Join-Path $kit "Include\$sdk\um")
$command.EnvironmentVariables['LIB'] = (Join-Path $tools 'lib\x64') + ';' +
    (Join-Path $kit "Lib\$sdk\ucrt\x64") + ';' + (Join-Path $kit "Lib\$sdk\um\x64")
$command.EnvironmentVariables['PATH'] = (Split-Path -Parent $compiler) + ';' + (Join-Path $kit "bin\$sdk\x64") + ';' + $env:PATH
foreach ($name in @('CL', '_CL_', 'LINK', '_LINK_')) { $command.EnvironmentVariables.Remove($name) }
$compilation = [Diagnostics.Process]::Start($command)
try {
    $compilation.WaitForExit()
    if ($compilation.ExitCode -ne 0) { throw 'Native splash compilation failed.' }
} finally {
    $compilation.Dispose()
}
Write-Output $binary
