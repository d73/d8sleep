param(
    [Parameter(Mandatory=$true)][ValidateSet('start','stop','launch','ui')][string]$Action,
    [string]$BrowserPath,
    [string]$BrowserArgumentsBase64,
    [string]$BrowserPathBase64
)
$ErrorActionPreference = 'Stop'
$projectDir = Split-Path -Parent $PSScriptRoot
$serverPath = Join-Path $projectDir 'src\server.py'
$entryPath = Join-Path $projectDir 'src\server-start.py'
$legacyServerPath = Join-Path $projectDir 'server.py'
$legacyEntryPath = Join-Path $projectDir 'server-start.py'
$dataDir = Join-Path $projectDir 'data'
$pidPath = Join-Path $dataDir 'd8sleep.pid'
$legacyPidPath = Join-Path $projectDir '.d8sleep.pid'
$errPath = Join-Path $dataDir 'logs\d8sleep-server-error.log'

function Move-LegacyPid {
    if (-not [IO.File]::Exists($legacyPidPath) -or (Test-Path -LiteralPath $pidPath)) { return }
    try {
        [void][IO.Directory]::CreateDirectory($dataDir)
        [IO.File]::Move($legacyPidPath, $pidPath)
    } catch {
        if (-not (Test-Path -LiteralPath $pidPath) -and [IO.File]::Exists($legacyPidPath)) { throw }
        return
    }
    Write-Host "Moved $legacyPidPath to $pidPath."
}

function Get-ManagedServer {
    if (-not (Test-Path -LiteralPath $pidPath)) { return $null }
    $idValue = 0
    if (-not [int]::TryParse((Get-Content -LiteralPath $pidPath -Raw).Trim(), [ref]$idValue)) { return $null }
    $process = Get-CimInstance Win32_Process -Filter "ProcessId = $idValue"
    if ($process -and $process.CommandLine -and
        ($process.CommandLine.Contains($entryPath) -or $process.CommandLine.Contains($serverPath) -or
         $process.CommandLine.Contains($legacyEntryPath) -or $process.CommandLine.Contains($legacyServerPath)) -and
        $process.Name -match '^python(w|3(\.\d+)?)?\.exe$') { return $process }
    return $null
}

function Find-Python {
    $candidates = @((Join-Path $env:LOCALAPPDATA 'Python\bin\python.exe'))
    $candidates += @(Get-Command python.exe -All -ErrorAction SilentlyContinue | ForEach-Object { $_.Source })
    foreach ($candidate in ($candidates | Select-Object -Unique)) {
        if (-not (Test-Path -LiteralPath $candidate)) { continue }
        $probe = $null
        try {
            $startInfo = [Diagnostics.ProcessStartInfo]::new($candidate)
            $startInfo.Arguments = '-c "import sys; sys.exit(int(sys.version_info < (3, 10)))"'
            $startInfo.UseShellExecute = $false
            $startInfo.CreateNoWindow = $true
            $startInfo.RedirectStandardOutput = $true
            $startInfo.RedirectStandardError = $true
            $probe = [Diagnostics.Process]::Start($startInfo)
            if (-not $probe.WaitForExit(3000)) {
                $probe.Kill()
                continue
            }
            if ($probe.ExitCode -eq 0) { return $candidate }
        } catch {
            continue
        } finally {
            if ($probe) { $probe.Dispose() }
        }
    }
    throw 'Python 3.10 or newer was not found. Install Python and try again.'
}

function Get-ConfiguredPort {
    $value = [Environment]::GetEnvironmentVariable('PORT')
    # Windows PowerShell's .NET getter returns null for empty inherited values.
    if ($null -eq $value -and [Environment]::GetEnvironmentVariables().Keys -contains 'PORT') {
        $value = ''
    }
    $envPath = Join-Path $projectDir 'config\.env'
    if (-not (Test-Path -LiteralPath $envPath)) { $envPath = Join-Path $projectDir '.env' }
    if ($null -eq $value -and [IO.File]::Exists($envPath)) {
        # config.load_env reads UTF-8 with an optional BOM and keeps the first value.
        $utf8 = [Text.UTF8Encoding]::new($false, $true)
        $text = $utf8.GetString([IO.File]::ReadAllBytes($envPath))
        if ($text.StartsWith([string][char]0xFEFF, [StringComparison]::Ordinal)) { $text = $text.Substring(1) }
        foreach ($line in ($text -split '\r\n|[\n\r\x0B\x0C\x1C-\x1E\x85\u2028\u2029]')) {
            $parts = $line.Trim() -split '=', 2
            if ($parts.Count -eq 2 -and $parts[0].Trim() -eq 'PORT') {
                $value = $parts[1].Trim().Trim('"').Trim("'")
                break
            }
        }
    }
    if ($null -eq $value) { return 8787 }

    # Python int accepts Unicode decimal digits and underscores between digits.
    $digits = [regex]::Replace($value.Trim(), '\p{Nd}|[\uD800-\uDBFF][\uDC00-\uDFFF]', {
        param($digit)
        $number = [Globalization.CharUnicodeInfo]::GetDecimalDigitValue($digit.Value, 0)
        if ($number -lt 0) { return $digit.Value }
        return [string]$number
    })
    $port = 0
    if ($digits -notmatch '^[+-]?[0-9](?:_?[0-9])*\z' -or
        -not [int]::TryParse($digits.Replace('_', ''), [Globalization.NumberStyles]::AllowLeadingSign,
            [Globalization.CultureInfo]::InvariantCulture, [ref]$port) -or $port -lt 1 -or $port -gt 65535) {
        throw 'Set PORT to a number from 1 to 65535, or leave it unset to use 8787.'
    }
    return $port
}

function Test-ServerReady([int]$Port, [int]$TimeoutMs = 1000) {
    $handler = [Net.Http.HttpClientHandler]::new()
    $handler.UseProxy = $false
    $handler.AllowAutoRedirect = $false
    $http = [Net.Http.HttpClient]::new($handler)
    $http.Timeout = [TimeSpan]::FromMilliseconds($TimeoutMs)
    $http.MaxResponseContentBufferSize = 64KB
    $response = $null
    try {
        $response = $http.GetAsync("http://127.0.0.1:$Port/manifest.webmanifest").GetAwaiter().GetResult()
        if ($response.StatusCode -ne 200 -or $response.Content.Headers.ContentType.MediaType -ne 'application/manifest+json') {
            return $false
        }
        $manifest = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult() | ConvertFrom-Json
        return $manifest.name -is [string] -and $manifest.name -ceq 'd8sleep' -and
            $manifest.id -is [string] -and $manifest.id -ceq '/'
    } catch {
        return $false
    } finally {
        if ($response) { $response.Dispose() }
        $http.Dispose()
    }
}

function Wait-ServerReady([int]$Port, [Diagnostics.Process]$Process) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $deadlineMs = 10000
    while (($remaining = $deadlineMs - $clock.ElapsedMilliseconds) -gt 0) {
        if ($Process.HasExited) { break }
        if (Test-ServerReady $Port ([Math]::Min(1000, $remaining))) {
            if (-not $Process.HasExited) { return }
            break
        }
        $remaining = $deadlineMs - $clock.ElapsedMilliseconds
        if ($remaining -gt 0) { Start-Sleep -Milliseconds ([Math]::Min(250, $remaining)) }
    }
    if ($Process.HasExited) {
        throw "d8sleep exited before it was ready on localhost:${Port}. Check $errPath; the port may already be in use."
    }
    throw "d8sleep did not respond on localhost:${Port}. Check $errPath."
}

function Start-Server([int]$Port) {
    if (Test-ServerReady $Port) {
        Write-Host 'd8sleep is already running.'
        Write-Host "http://localhost:$Port"
        return
    }
    $existing = Get-ManagedServer
    if ($existing) {
        $existingProcess = Get-Process -Id $existing.ProcessId -ErrorAction SilentlyContinue
        if ($existingProcess) {
            try {
                Wait-ServerReady $Port $existingProcess
                Write-Host "d8sleep is already running (PID $($existingProcess.Id))."
                Write-Host "http://localhost:$Port"
                return
            } finally {
                $existingProcess.Dispose()
            }
        }
    }
    Write-Host 'Starting d8sleep...'
    $python = Find-Python
    [void][IO.Directory]::CreateDirectory($dataDir)
    if (Test-Path -LiteralPath $pidPath) { Remove-Item -LiteralPath $pidPath -Force }
    $process = Start-Process -FilePath $python -ArgumentList @('-u', ('"' + $entryPath + '"'), '--managed-logs') `
        -WorkingDirectory $projectDir -WindowStyle Hidden -PassThru
    try {
        Wait-ServerReady $Port $process
        Set-Content -LiteralPath $pidPath -Value $process.Id -Encoding ascii
        Write-Host "d8sleep started (PID $($process.Id))."
        Write-Host "http://localhost:$Port"
    } catch {
        if (-not $process.HasExited) { Stop-Process -InputObject $process -Force -ErrorAction SilentlyContinue }
        throw
    } finally {
        $process.Dispose()
    }
}

function Stop-Server {
    $existing = Get-ManagedServer
    if (-not $existing) {
        if (Test-Path -LiteralPath $pidPath) { Remove-Item -LiteralPath $pidPath -Force }
        Write-Host 'd8sleep is not running from start.bat.'
        return
    }
    Write-Host "Stopping d8sleep (PID $($existing.ProcessId))..."
    Stop-Process -Id $existing.ProcessId -ErrorAction Stop
    Remove-Item -LiteralPath $pidPath -Force
    Write-Host 'd8sleep stopped.'
}

try {
    if ($Action -eq 'ui') {
        # The installed shortcut carries the browser profile and app ID.
        $programs = [Environment]::GetFolderPath('Programs')
        $desktop = [Environment]::GetFolderPath('DesktopDirectory')
        $shortcut = Get-ChildItem -LiteralPath $programs -Filter 'd8sleep.lnk' -File -Recurse |
            Select-Object -First 1
        if (-not $shortcut) {
            $shortcut = Get-Item -LiteralPath (Join-Path $desktop 'd8sleep.lnk') -ErrorAction SilentlyContinue
        }
        if (-not $shortcut) { throw 'No installed d8sleep shortcut was found. Install d8sleep in Chrome or Edge first.' }
        Start-Process -FilePath $shortcut.FullName
        return
    }

    if ($Action -ne 'stop') { Add-Type -AssemblyName System.Net.Http }
    # Serialize starts and stops for this checkout.
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $pathHash = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($projectDir.ToUpperInvariant())))
    } finally {
        $sha.Dispose()
    }
    $mutex = [Threading.Mutex]::new($false, "Local\d8sleep-app-control-$pathHash")
    $locked = $false
    try {
        try {
            $locked = $mutex.WaitOne([TimeSpan]::FromSeconds(30))
        } catch [System.Threading.AbandonedMutexException] {
            $locked = $true
        }
        if (-not $locked) { throw 'Timed out waiting for another d8sleep startup or shutdown.' }

        Move-LegacyPid
        switch ($Action) {
            'stop' { Stop-Server }
            'start' { Start-Server (Get-ConfiguredPort) }
            'launch' {
                if ($BrowserPathBase64) {
                    $BrowserPath = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($BrowserPathBase64))
                }
                if (-not $BrowserPath -or -not $BrowserArgumentsBase64) { throw 'The PWA shortcut is incomplete.' }
                $browserArguments = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($BrowserArgumentsBase64))
                Start-Server (Get-ConfiguredPort)
            }
        }
    } finally {
        if ($locked) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
    if ($Action -eq 'launch') {
        Start-Process -FilePath $BrowserPath -ArgumentList $browserArguments
    }
} catch {
    if ($Action -eq 'launch') {
        $dialog = New-Object -ComObject WScript.Shell
        [void]$dialog.Popup($_.Exception.Message, 0, 'd8sleep could not open', 16)
    }
    Write-Error $_
    exit 1
}
