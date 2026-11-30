param(
    [switch]$Restore,
    [string[]]$ShortcutRoot = @(
        [Environment]::GetFolderPath('DesktopDirectory')
        [Environment]::GetFolderPath('Programs')
    )
)

$ErrorActionPreference = 'Stop'
$shell = New-Object -ComObject WScript.Shell
$launcher = Join-Path $PSScriptRoot 'app-control.ps1'
$shim = Join-Path $PSScriptRoot 'launch-pwa.vbs'
$powershell = (Get-Command powershell.exe -CommandType Application).Source
$wscript = Join-Path ([Environment]::SystemDirectory) 'wscript.exe'
$prefix = '//B //Nologo "' + $shim + '" '
$base64Part = '[A-Za-z0-9+/]+={0,2}'
$wrappedPattern = '^' + [regex]::Escape($prefix) + "(?<browser>$base64Part) (?<arguments>$base64Part)$"
$legacyPrefix = '-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $launcher + '" launch -BrowserPath '
$legacyPattern = '^' + [regex]::Escape($legacyPrefix) +
    '"(?<browser>[^"]+)" -BrowserArgumentsBase64 (?<arguments>' + $base64Part + ')$'
$found = $false

foreach ($folder in ($ShortcutRoot | Select-Object -Unique)) {
    if (-not $folder -or -not (Test-Path -LiteralPath $folder -PathType Container)) { continue }
    foreach ($file in (Get-ChildItem -LiteralPath $folder -Filter 'd8sleep.lnk' -File -Recurse)) {
        $shortcut = $shell.CreateShortcut($file.FullName)
        if ($shortcut.TargetPath -eq $wscript -and $shortcut.Arguments -match $wrappedPattern) {
            $browser = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Matches.browser))
            $arguments = $Matches.arguments
            if (-not $Restore) {
                $found = $true
                Write-Host "Already configured $($file.FullName)"
                continue
            }
        } elseif ($shortcut.TargetPath -eq $powershell -and $shortcut.Arguments -match $legacyPattern) {
            $browser = $Matches.browser
            $arguments = $Matches.arguments
        } else {
            $browser = $shortcut.TargetPath
            if ($Restore -or
                [IO.Path]::GetFileName($browser) -notin @('chrome_proxy.exe', 'msedge_proxy.exe', 'chrome.exe', 'msedge.exe') -or
                $shortcut.Arguments -notmatch '(?:^|\s)--app-id=[a-z]{32}(?:\s|$)') {
                continue
            }
            $arguments = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($shortcut.Arguments))
        }

        $found = $true
        if ($Restore) {
            $shortcut.TargetPath = $browser
            $shortcut.Arguments = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($arguments))
            $message = 'Restored'
        } else {
            $browserBase64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($browser))
            $shortcut.TargetPath = $wscript
            $shortcut.Arguments = "$prefix$browserBase64 $arguments"
            $message = 'Configured'
        }
        $shortcut.Save()
        Write-Host "$message $($file.FullName)"
    }
}

if (-not $found) {
    if ($Restore) { throw 'No d8sleep shortcuts configured by this checkout were found.' }
    throw 'No installed d8sleep shortcuts were found. Install d8sleep in Chrome or Edge first.'
}
