param(
    [Parameter(Mandatory=$true)][ValidateSet('start','stop','launch','ui')][string]$Action,
    [string]$BrowserPath,
    [string]$BrowserArgumentsBase64,
    [string]$BrowserPathBase64,
    [switch]$FromShortcut,
    [switch]$AwaitDisplay
)
$ErrorActionPreference = 'Stop'
$projectDir = Split-Path -Parent $PSScriptRoot
$serverPath = Join-Path $projectDir 'src\server.py'
$entryPath = Join-Path $projectDir 'src\server-start.py'
$legacyServerPath = Join-Path $projectDir 'server.py'
$legacyEntryPath = Join-Path $projectDir 'server-start.py'
$dataDir = Join-Path $projectDir 'data'
$pidPath = Join-Path $dataDir 'd8sleep.pid'
$desktopPath = Join-Path $dataDir 'd8sleep-desktop.json'
$legacyPidPath = Join-Path $projectDir '.d8sleep.pid'
$errPath = Join-Path $dataDir 'logs\d8sleep-server-error.log'

function Open-PrivateDisplayPipe {
    # The native launcher passes a process-local handle, separate from stdio.
    # Remove its bootstrap value and clear inheritance before starting any child.
    $encodedHandle = $env:D8SLEEP_DISPLAY_PIPE
    Remove-Item Env:D8SLEEP_DISPLAY_PIPE -ErrorAction SilentlyContinue
    $value = 0L
    if (-not [long]::TryParse($encodedHandle, [Globalization.NumberStyles]::None,
        [Globalization.CultureInfo]::InvariantCulture, [ref]$value) -or $value -le 0) {
        throw 'Missing native display acknowledgment pipe.'
    }
    # Bind in-process because Add-Type can start a compiler.
    $assemblyName = [Reflection.AssemblyName]::new('D8SleepDisplayPipe')
    $assembly = [AppDomain]::CurrentDomain.DefineDynamicAssembly($assemblyName, [Reflection.Emit.AssemblyBuilderAccess]::Run)
    $type = $assembly.DefineDynamicModule('Native').DefineType('DisplayPipeNative')
    $flags = [Reflection.MethodAttributes]'Public, Static, PinvokeImpl'
    $signatures = @(
        @{ Name = 'GetFileType'; Result = [uint32]; Parameters = [type[]]@([IntPtr]) }
        @{ Name = 'SetHandleInformation'; Result = [bool]; Parameters = [type[]]@([IntPtr], [uint32], [uint32]) }
    )
    foreach ($signature in $signatures) {
        $method = $type.DefinePInvokeMethod($signature.Name, 'kernel32.dll', $flags,
            [Reflection.CallingConventions]::Standard, $signature.Result, $signature.Parameters,
            [Runtime.InteropServices.CallingConvention]::Winapi, [Runtime.InteropServices.CharSet]::None)
        $method.SetImplementationFlags($method.GetMethodImplementationFlags() -bor [Reflection.MethodImplAttributes]::PreserveSig)
    }
    $native = $type.CreateType()
    $writer = [IntPtr]::new($value)
    if ($native::GetFileType($writer) -ne 3 -or -not $native::SetHandleInformation($writer, 1, 0)) {
        throw 'Could not isolate the native display acknowledgment pipe.'
    }
    $handle = [Microsoft.Win32.SafeHandles.SafeFileHandle]::new($writer, $true)
    try {
        return [IO.FileStream]::new($handle, [IO.FileAccess]::Write)
    } catch {
        $handle.Dispose()
        throw
    }
}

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

function New-ChildStartInfo([string]$Path, [string]$Arguments, [string]$WorkingDirectory = $projectDir) {
    $startInfo = [Diagnostics.ProcessStartInfo]::new($Path, $Arguments)
    $startInfo.WorkingDirectory = $WorkingDirectory
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    foreach ($name in @($startInfo.EnvironmentVariables.Keys)) {
        if ($name.StartsWith('EIGHT_', [StringComparison]::OrdinalIgnoreCase)) {
            $startInfo.EnvironmentVariables.Remove($name)
        }
    }
    return $startInfo
}

function Start-BackgroundChild([string]$Path, [string]$Arguments, [string]$WorkingDirectory, [switch]$Managed) {
    # Shell launches detach from captured output and preserve .lnk activation.
    # Give the short-lived launcher a filtered environment without changing ours.
    $command = @'
$ErrorActionPreference = 'Stop'
$request = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String([Console]::ReadLine())) | ConvertFrom-Json
$options = @{ FilePath = $request.Path }
if ($request.Arguments) { $options.ArgumentList = $request.Arguments }
if ($request.WorkingDirectory) { $options.WorkingDirectory = $request.WorkingDirectory }
if ($request.Managed) {
    $server = Start-Process @options -WindowStyle Hidden -PassThru
    try {
        $created = 0
        try { $created = $server.StartTime.ToFileTimeUtc() } catch { }
        [Console]::WriteLine(('{0} {1}' -f $server.Id, $created))
    } finally {
        $server.Dispose()
    }
} else {
    Start-Process @options
}
'@
    $payload = @{ Path = $Path; Arguments = $Arguments; WorkingDirectory = $WorkingDirectory
        Managed = $Managed.IsPresent } | ConvertTo-Json -Compress
    $commandBase64 = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
    $payloadBase64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($payload))
    $powershell = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
    $startInfo = New-ChildStartInfo $powershell "-NoProfile -NonInteractive -EncodedCommand $commandBase64" (Get-Location).ProviderPath
    $startInfo.RedirectStandardInput = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $process = [Diagnostics.Process]::Start($startInfo)
    try {
        $output = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        $process.StandardInput.WriteLine($payloadBase64)
        $process.StandardInput.Close()
        if (-not $process.WaitForExit(10000)) {
            $process.Kill()
            throw "Timed out launching $Path."
        }
        [void]$stderr.GetAwaiter().GetResult()
        if ($process.ExitCode -ne 0) { throw "Could not launch $Path." }
        return $output.GetAwaiter().GetResult().Trim()
    } finally {
        $process.Dispose()
    }
}

function Find-Python {
    if ($script:pythonPath) { return $script:pythonPath }
    $candidates = @((Join-Path $env:LOCALAPPDATA 'Python\bin\python.exe'))
    $candidates += @(Get-Command python.exe -All -ErrorAction SilentlyContinue | ForEach-Object { $_.Source })
    foreach ($candidate in ($candidates | Select-Object -Unique)) {
        if (-not (Test-Path -LiteralPath $candidate)) { continue }
        $probe = $null
        try {
            # Resolve Python Manager and venv forwarding executables to the
            # real interpreter so process ownership checks use the listener PID.
            $probeCode = 'import base64, sys; print(base64.b64encode(sys._base_executable.encode()).decode()); sys.exit(int(sys.version_info < (3, 10)))'
            $startInfo = New-ChildStartInfo $candidate ('-c "' + $probeCode + '"')
            $startInfo.RedirectStandardOutput = $true
            $startInfo.RedirectStandardError = $true
            $probe = [Diagnostics.Process]::Start($startInfo)
            if (-not $probe.WaitForExit(3000)) {
                $probe.Kill()
                continue
            }
            if ($probe.ExitCode -eq 0) {
                $encoded = $probe.StandardOutput.ReadToEnd().Trim()
                $resolved = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($encoded))
                if ($resolved -and (Test-Path -LiteralPath $resolved -PathType Leaf)) {
                    $script:pythonPath = $resolved
                    return $resolved
                }
            }
        } catch {
            continue
        } finally {
            if ($probe) { $probe.Dispose() }
        }
    }
    throw 'Python 3.10 or newer was not found. Install Python and try again.'
}

function Read-CanonicalPort {
    # Use the server's strict JSON reader, including its exact key and number semantics.
    $python = Find-Python
    $startInfo = New-ChildStartInfo $python '-E -s -B -c "from src.config import read_server_port; port = read_server_port(); print(port if port is not None else 0)"'
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $process = [Diagnostics.Process]::Start($startInfo)
    try {
        $output = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(10000)) {
            $process.Kill()
            throw 'Timed out reading config/server.json.'
        }
        [void]$stderr.GetAwaiter().GetResult()
        if ($process.ExitCode -ne 0) {
            throw 'Set port in config/server.json to an integer from 1 to 65535.'
        }
        return [int]$output.GetAwaiter().GetResult().Trim()
    } finally {
        $process.Dispose()
    }
}

function Convert-TextPort([string]$Value, [string]$ErrorMessage) {
    # Python int accepts Unicode decimal digits and underscores between digits.
    $digits = [regex]::Replace($Value.Trim(), '\p{Nd}|[\uD800-\uDBFF][\uDC00-\uDFFF]', {
        param($digit)
        $number = [Globalization.CharUnicodeInfo]::GetDecimalDigitValue($digit.Value, 0)
        if ($number -lt 0) { return $digit.Value }
        return [string]$number
    })
    $port = 0
    if ($digits -notmatch '^[+-]?[0-9](?:_?[0-9])*\z' -or
        -not [int]::TryParse($digits.Replace('_', ''), [Globalization.NumberStyles]::AllowLeadingSign,
            [Globalization.CultureInfo]::InvariantCulture, [ref]$port) -or $port -lt 1 -or $port -gt 65535) {
        throw $ErrorMessage
    }
    return $port
}

function Get-ConfiguredPort {
    $value = [Environment]::GetEnvironmentVariable('PORT')
    # Windows PowerShell's .NET getter returns null for empty inherited values.
    if ($null -eq $value -and [Environment]::GetEnvironmentVariables().Keys -contains 'PORT') {
        $value = ''
    }
    if ($null -ne $value) {
        return Convert-TextPort $value 'Set PORT to a number from 1 to 65535.'
    }
    $configDir = Get-Item -LiteralPath (Join-Path $projectDir 'config') -Force -ErrorAction SilentlyContinue
    if (($configDir -and (-not $configDir.PSIsContainer -or $configDir.Attributes.HasFlag([IO.FileAttributes]::ReparsePoint))) -or
        (Test-Path -LiteralPath (Join-Path $projectDir 'config\server.json'))) {
        $port = Read-CanonicalPort
        if ($port) { return $port }
    }

    $relativePath = 'config/.env'
    $legacy = Get-Item -LiteralPath (Join-Path $projectDir $relativePath) -Force -ErrorAction SilentlyContinue
    if (-not $legacy) {
        $relativePath = '.env'
        $legacy = Get-Item -LiteralPath (Join-Path $projectDir $relativePath) -Force -ErrorAction SilentlyContinue
    }
    if (-not $legacy) { return 8787 }
    $message = "Set PORT in $relativePath to a number from 1 to 65535."
    if ($legacy.PSIsContainer -or $legacy.Attributes.HasFlag([IO.FileAttributes]::ReparsePoint)) { throw $message }
    try {
        $utf8 = [Text.UTF8Encoding]::new($false, $true)
        $text = $utf8.GetString([IO.File]::ReadAllBytes($legacy.FullName))
    } catch {
        throw $message
    }
    if ($text.StartsWith([string][char]0xFEFF, [StringComparison]::Ordinal)) { $text = $text.Substring(1) }
    foreach ($line in ($text -split '\r\n|[\n\r\x0B\x0C\x1C-\x1E\x85\u2028\u2029]')) {
        $parts = $line.Trim() -split '=', 2
        if ($parts.Count -eq 2 -and $parts[0].Trim() -eq 'PORT' -and $line.IndexOf([char]0) -lt 0) {
            return Convert-TextPort ($parts[1].Trim().Trim('"').Trim("'")) $message
        }
    }
    return 8787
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
        # A managed desktop listener intentionally rejects this LAN readiness host.
        $http.DefaultRequestHeaders.Host = "localhost:$Port"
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
    $identity = Start-BackgroundChild $python ('-u "' + $entryPath + '" --managed-logs') $projectDir -Managed
    $childId, $created = $identity -split ' ', 2
    $process = Get-Process -Id $childId -ErrorAction SilentlyContinue
    $sameProcess = $false
    if ($process) {
        try { $sameProcess = $process.StartTime.ToFileTimeUtc() -eq [long]$created } catch { }
    }
    if (-not $sameProcess) {
        if ($process) { $process.Dispose() }
        throw "d8sleep exited before it was ready on localhost:${Port}. Check $errPath; the port may already be in use."
    }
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


function Read-DesktopState {
    $directory = Get-Item -LiteralPath $dataDir -Force -ErrorAction SilentlyContinue
    if (-not $directory -or -not $directory.PSIsContainer -or
        $directory.Attributes.HasFlag([IO.FileAttributes]::ReparsePoint)) { return }
    $file = Get-Item -LiteralPath $desktopPath -Force -ErrorAction SilentlyContinue
    if (-not $file -or $file.PSIsContainer -or $file.Length -gt 1024 -or
        $file.Attributes.HasFlag([IO.FileAttributes]::ReparsePoint)) { return }
    try {
        $state = Get-Content -LiteralPath $desktopPath -Raw | ConvertFrom-Json
        if ($state.pid -is [int] -and $state.pid -gt 0 -and
            $state.port -is [int] -and $state.port -ge 1 -and $state.port -le 65535) {
            return $state
        }
    } catch {
        return
    }
}

function Get-DesktopUrl([int]$Port) {
    return ([uri]"http://127.0.0.1:$Port/").AbsoluteUri
}

function Test-DesktopListener([int]$Port, [int]$ProcessId) {
    # netstat can report listener ownership without an elevated PowerShell session.
    $exe = Join-Path ([Environment]::SystemDirectory) 'netstat.exe'
    $startInfo = New-ChildStartInfo $exe '-ano -p TCP'
    $startInfo.RedirectStandardOutput = $true
    $process = [Diagnostics.Process]::Start($startInfo)
    try {
        $output = $process.StandardOutput.ReadToEndAsync()
        if (-not $process.WaitForExit(2500)) {
            $process.Kill()
            return $false
        }
        $lines = $output.GetAwaiter().GetResult()
        return $process.ExitCode -eq 0 -and
            $lines -match "(?m)^\s*TCP\s+127\.0\.0\.1:$Port\s+0\.0\.0\.0:0\s+\S+\s+$ProcessId[ \t\r]*$"
    } finally {
        $process.Dispose()
    }
}

function Get-DesktopActivation($State, [Diagnostics.Process]$Process, [switch]$RetryFailed) {
    if ($Process.HasExited -or $State.pid -ne $Process.Id -or
        -not (Test-DesktopListener $State.port $Process.Id)) { return $null }
    $handler = [Net.Http.HttpClientHandler]::new()
    $handler.UseProxy = $false
    $handler.AllowAutoRedirect = $false
    $http = [Net.Http.HttpClient]::new($handler)
    $http.Timeout = [TimeSpan]::FromSeconds(1)
    $http.MaxResponseContentBufferSize = 1024
    $http.DefaultRequestHeaders.Add('X-D8Sleep-Launcher', '1')
    try {
        $url = Get-DesktopUrl $State.port
        $identity = $http.GetStringAsync($url + 'api/desktop-ready').GetAwaiter().GetResult() | ConvertFrom-Json
        if ($identity.pid -isnot [int] -or $identity.port -isnot [int] -or
            $identity.pid -ne $State.pid -or $identity.port -ne $State.port -or $Process.HasExited -or
            -not (Test-DesktopListener $State.port $Process.Id)) { return $null }
        if ($RetryFailed) { $http.DefaultRequestHeaders.Add('X-D8Sleep-Retry', '1') }
        if ($AwaitDisplay) { $http.DefaultRequestHeaders.Add('X-D8Sleep-Display', '1') }
        $reservation = $http.PostAsync($url + 'api/desktop-activation', $null).GetAwaiter().GetResult()
        try {
            if (-not $reservation.IsSuccessStatusCode) { return $null }
            $result = $reservation.Content.ReadAsStringAsync().GetAwaiter().GetResult() | ConvertFrom-Json
            if ($result.pid -is [int] -and $result.port -is [int] -and $result.activate -is [bool] -and
                $result.pid -eq $State.pid -and $result.port -eq $State.port -and
                (-not $AwaitDisplay -or ($result.displayAttempt -is [string] -and $result.displayAttempt -cmatch '\A[A-Za-z0-9_-]{43}\z')) -and
                -not $Process.HasExited -and (Test-DesktopListener $State.port $Process.Id)) { return $result }
        } finally {
            $reservation.Dispose()
        }
    } catch {
        return $null
    } finally {
        $http.Dispose()
    }
}

function Wait-DesktopDisplay($Display) {
    $process = Get-Process -Id $Display.Pid -ErrorAction SilentlyContinue
    if (-not $process) { return $false }
    try {
        if ($process.StartTime.ToFileTimeUtc() -ne $Display.Created -or
            -not (Test-DesktopListener $Display.Port $Display.Pid)) { return $false }

        $handler = [Net.Http.HttpClientHandler]::new()
        $handler.UseProxy = $false
        $handler.AllowAutoRedirect = $false
        $http = [Net.Http.HttpClient]::new($handler)
        $http.Timeout = [TimeSpan]::FromSeconds(1)
        $http.MaxResponseContentBufferSize = 1024
        $http.DefaultRequestHeaders.Add('X-D8Sleep-Launcher', '1')
        $url = (Get-DesktopUrl $Display.Port) + 'api/desktop-display-status'
        $payload = @{ attempt = $Display.Attempt } | ConvertTo-Json -Compress
        $watch = [Diagnostics.Stopwatch]::StartNew()
        try {
            while (-not $process.HasExited -and $watch.ElapsedMilliseconds -lt 18000) {
                $content = [Net.Http.StringContent]::new($payload, [Text.Encoding]::UTF8, 'application/json')
                try {
                    $reply = $http.PostAsync($url, $content).GetAwaiter().GetResult()
                    try {
                        if (-not $reply.IsSuccessStatusCode) { return $false }
                        $result = $reply.Content.ReadAsStringAsync().GetAwaiter().GetResult() | ConvertFrom-Json
                        if ($result.pid -isnot [int] -or $result.port -isnot [int] -or
                            $result.pid -ne $Display.Pid -or $result.port -ne $Display.Port) { return $false }
                        if ($result.display -ceq 'visible') {
                            return -not $process.HasExited -and (Test-DesktopListener $Display.Port $Display.Pid)
                        }
                        if ($result.display -cne 'pending') { return $false }
                    } finally {
                        $reply.Dispose()
                    }
                } finally {
                    $content.Dispose()
                }
                Start-Sleep -Milliseconds 125
            }
        } finally {
            $http.Dispose()
        }
    } catch {
        return $false
    } finally {
        $process.Dispose()
    }
    return $false
}

function Get-DesktopAppId([string]$Url) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        # Chromium hashes the absolute manifest ID twice, then encodes the first 16 bytes.
        $digest = $sha.ComputeHash($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Url)))
        $hex = [BitConverter]::ToString($digest, 0, 16).Replace('-', '')
        return -join ($hex.ToCharArray() | ForEach-Object {
            [char]([int][char]'a' + [Convert]::ToInt32([string]$_, 16))
        })
    } finally {
        $sha.Dispose()
    }
}

function Get-DesktopBrowser([string]$Url, [string]$Candidate, [string]$Arguments) {
    if (-not $Candidate -or -not $Arguments) { return }
    $product = switch ([IO.Path]::GetFileName($Candidate)) {
        { $_ -in @('chrome.exe', 'chrome_proxy.exe') } { 'Google\Chrome' }
        { $_ -in @('msedge.exe', 'msedge_proxy.exe') } { 'Microsoft\Edge' }
    }
    if (-not $product -or -not (Test-Path -LiteralPath $Candidate -PathType Leaf)) { return }
    $trustedPaths = @(
        foreach ($base in @($env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:LOCALAPPDATA)) {
            if ($base) { Join-Path $base "$product\Application\$([IO.Path]::GetFileName($Candidate))" }
        }
    )
    if ($Candidate -notin $trustedPaths) { return }

    # Accept only Chromium's profile-and-app shortcut arguments. URL overrides and
    # alternate user-data directories make the effective launch target ambiguous.
    $pattern = '\A\s*--profile-directory=(?:"(?<profile>[A-Za-z0-9 _-]+)"|(?<profile>[A-Za-z0-9_-]+))\s+--app-id=(?<id>[a-p]{32})\s*\z'
    if ($Arguments -cnotmatch $pattern) { return }
    $profile = $Matches.profile
    $id = $Matches.id
    if ($id -cne (Get-DesktopAppId $Url)) { return }
    # A shortcut can outlive an uninstall. Require the OS integration files in
    # that browser profile as well. Chromium enforces same-origin start URL and ID.
    $profileRoot = Join-Path $env:LOCALAPPDATA "$product\User Data\$profile"
    $app = Join-Path $profileRoot "Web Applications\_crx_$id"
    if (-not (Test-Path -LiteralPath $app -PathType Container)) { return }
    return [pscustomobject]@{ Path = $Candidate; Arguments = "--profile-directory=""$profile"" --app-id=$id" }
}

function Find-DesktopBrowser([string]$Url, [string]$Candidate, [string]$Arguments) {
    $match = Get-DesktopBrowser $Url $Candidate $Arguments
    if ($match) { return $match }
    try {
        $shell = New-Object -ComObject WScript.Shell
        $wscript = Join-Path ([Environment]::SystemDirectory) 'wscript.exe'
        $shimPattern = '^//B //Nologo "' +
            [regex]::Escape((Join-Path $PSScriptRoot 'launch-pwa.vbs')) +
            '" (?<browser>[A-Za-z0-9+/]+={0,2}) (?<arguments>[A-Za-z0-9+/]+={0,2})$'
        $matchesFound = @(
            foreach ($folder in @([Environment]::GetFolderPath('Programs'), [Environment]::GetFolderPath('DesktopDirectory'))) {
                if (-not $folder) { continue }
                foreach ($file in (Get-ChildItem -LiteralPath $folder -Filter 'd8sleep.lnk' -File -Recurse -ErrorAction SilentlyContinue)) {
                    $link = $shell.CreateShortcut($file.FullName)
                    $target = $link.TargetPath
                    $argsText = $link.Arguments
                    if ($target -eq $wscript -and $argsText -match $shimPattern) {
                        $target = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Matches.browser))
                        $argsText = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Matches.arguments))
                    }
                    Get-DesktopBrowser $Url $target $argsText
                }
            }
        )
        $unique = @($matchesFound | Group-Object Path, Arguments)
        if ($unique.Count -eq 1) { return $unique[0].Group[0] }
    } catch {
        # An unreadable or ambiguous browser installation falls back to the verified URL.
    }
}

function Open-Desktop([string]$Url, [string]$Candidate, [string]$Arguments) {
    $browser = Find-DesktopBrowser $Url $Candidate $Arguments
    if ($browser) {
        try {
            [void](Start-BackgroundChild $browser.Path $browser.Arguments $projectDir)
            return
        } catch {
            Write-Verbose 'Could not open the installed app. Opening the desktop URL.'
        }
    }
    [void](Start-BackgroundChild $Url)
}

function Start-DesktopChild([string]$Python) {
    $arguments = '-u "' + $entryPath + '" --managed-logs --desktop'
    $windowless = Join-Path (Split-Path -Parent $Python) 'pythonw.exe'
    if ($Action -eq 'launch' -and $FromShortcut -and (Test-Path -LiteralPath $windowless -PathType Leaf)) {
        # Give the child dedicated handles so a captured controller's pipes
        # reach EOF when it exits. Python uses the managed files for logging.
        $info = New-ChildStartInfo $windowless $arguments
        $info.RedirectStandardInput = $true
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        $child = [Diagnostics.Process]::Start($info)
        try {
            $child.StandardInput.Close()
            $child.StandardOutput.Close()
            $child.StandardError.Close()
            return [pscustomobject]@{ Id = $child.Id; Created = $child.StartTime.ToFileTimeUtc() }
        } finally {
            $child.Dispose()
        }
    }
    $identity = Start-BackgroundChild $Python $arguments $projectDir -Managed
    $childId, $created = $identity -split ' ', 2
    return [pscustomobject]@{ Id = [int]$childId; Created = [long]$created }
}

function Start-Desktop([string]$Candidate, [string]$Arguments) {
    $process = $null
    $started = $false
    try {
        $state = Read-DesktopState
        if ($state) {
            $observed = Get-CimInstance Win32_Process -Filter "ProcessId = $($state.pid)"
            $desktopCommand = '"?' + [regex]::Escape($entryPath) + '"?\s+--managed-logs\s+--desktop\s*\z'
            if ($observed -and $observed.Name -match '^python(w|3(\.\d+)?)?\.exe$' -and
                $observed.CommandLine -match ('\s' + $desktopCommand)) {
                $process = Get-Process -Id $state.pid -ErrorAction SilentlyContinue
                if ($process) { $activation = Get-DesktopActivation $state $process -RetryFailed }
                if ($activation) {
                    if ($activation.activate) { Open-Desktop (Get-DesktopUrl $state.port) $Candidate $Arguments }
                    if ($AwaitDisplay) {
                        return @{ Pid = $process.Id; Created = $process.StartTime.ToFileTimeUtc()
                            Port = $state.port; Attempt = $activation.displayAttempt }
                    }
                    return
                }
                if ($process) {
                    # A server may be in its idle shutdown grace after closing its listener.
                    # Never start a second instance until the first exits.
                    if (-not $process.WaitForExit(3000)) { throw 'The existing d8sleep desktop server could not be verified.' }
                    $process.Dispose()
                    $process = $null
                }
            }
        }

        $python = Find-Python
        $identity = Start-DesktopChild $python
        $process = Get-Process -Id $identity.Id -ErrorAction SilentlyContinue
        if (-not $process -or $process.StartTime.ToFileTimeUtc() -ne $identity.Created) {
            throw "d8sleep exited before its desktop server was ready. Check $errPath."
        }
        $started = $true
        $watch = [Diagnostics.Stopwatch]::StartNew()
        while (-not $process.HasExited -and $watch.ElapsedMilliseconds -lt 10000) {
            $state = Read-DesktopState
            if ($state) {
                $activation = Get-DesktopActivation $state $process
                if ($activation) {
                    if ($activation.activate) { Open-Desktop (Get-DesktopUrl $state.port) $Candidate $Arguments }
                    if ($AwaitDisplay) {
                        return @{ Pid = $process.Id; Created = $process.StartTime.ToFileTimeUtc()
                            Port = $state.port; Attempt = $activation.displayAttempt }
                    }
                    return
                }
            }
            Start-Sleep -Milliseconds 50
        }
        throw "d8sleep did not start a verified desktop listener. Check $errPath."
    } catch {
        if ($started) {
            if (-not $process.HasExited) {
                $process.Kill()
                if (-not $process.WaitForExit(3000)) { throw 'The failed desktop server did not exit after cleanup.' }
            }
            $state = Read-DesktopState
            if ($state -and $state.pid -eq $process.Id) {
                Remove-Item -LiteralPath $desktopPath -ErrorAction SilentlyContinue
            }
        }
        throw
    } finally {
        if ($process) { $process.Dispose() }
    }
}


$displayPipe = $null
try {
    if ($Action -ne 'stop') {
        if ($AwaitDisplay) {
            if ($Action -ne 'launch') { throw 'Display acknowledgment requires a desktop launch.' }
            $displayPipe = Open-PrivateDisplayPipe
        }
        Add-Type -AssemblyName System.Net.Http
    }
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

        switch ($Action) {
            'stop' { Move-LegacyPid; Stop-Server }
            'start' { Move-LegacyPid; Start-Server (Get-ConfiguredPort) }
            'ui' { Start-Desktop }
            'launch' {
                if ($BrowserPathBase64) {
                    $BrowserPath = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($BrowserPathBase64))
                }
                $browserArguments = if ($BrowserArgumentsBase64) {
                    [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($BrowserArgumentsBase64))
                }
                $display = Start-Desktop $BrowserPath $browserArguments
            }
        }
    } finally {
        if ($locked) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
    if ($AwaitDisplay) {
        if (-not $display) { throw 'Dashboard launch did not return a verified display attempt.' }
        if (-not (Wait-DesktopDisplay $display)) { exit 2 }
        $message = [Text.Encoding]::ASCII.GetBytes("D8SLEEP_DISPLAYED`r`n")
        $displayPipe.Write($message, 0, $message.Length)
        $displayPipe.Flush()
    }
} catch {
    if ($Action -eq 'launch' -and -not $AwaitDisplay) {
        $dialog = New-Object -ComObject WScript.Shell
        [void]$dialog.Popup($_.Exception.Message, 0, 'd8sleep could not open', 16)
    }
    Write-Error $_
    exit 1
} finally {
    if ($displayPipe) { $displayPipe.Dispose() }
}
