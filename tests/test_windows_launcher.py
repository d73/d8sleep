import base64
import ctypes
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent


def encoded(text):
    return base64.b64encode(text.encode()).decode('ascii')


@contextmanager
def manifest_server(name='d8sleep'):
    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            if self.path != '/manifest.webmanifest':
                self.send_error(404)
                return
            content = json.dumps({'name': name, 'id': '/'}).encode()
            self.send_response(200)
            self.send_header('Content-Type', 'application/manifest+json')
            self.send_header('Content-Length', str(len(content)))
            self.end_headers()
            self.wfile.write(content)

        def log_message(self, *_):
            pass

    with ThreadingHTTPServer(('127.0.0.1', 0), Handler) as server:
        thread = threading.Thread(target=server.serve_forever)
        thread.start()
        try:
            yield server.server_port
        finally:
            server.shutdown()
            thread.join()


@unittest.skipUnless(sys.platform == 'win32', 'Windows launcher and shortcuts')
class WindowsLauncherTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.cleanup_checkout, temp)
        self.project = Path(temp.name) / 'disposable checkout'
        self.project.mkdir()
        self.scripts = self.project / 'scripts'
        self.src = self.project / 'src'
        self.logs = self.project / 'data' / 'logs'
        self.pid_file = self.logs.parent / 'd8sleep.pid'
        self.scripts.mkdir()
        self.src.mkdir()
        for name in ('app-control.ps1', 'install-pwa-launcher.ps1', 'launch-pwa.vbs'):
            shutil.copy2(ROOT / 'scripts' / name, self.scripts / name)
        for name in ('__init__.py', 'config.py', 'server-start.py'):
            shutil.copy2(ROOT / 'src' / name, self.src / name)
        system = Path(os.environ['SystemRoot']) / 'System32'
        self.wscript = system / 'wscript.exe'
        self.powershell = system / 'WindowsPowerShell' / 'v1.0' / 'powershell.exe'
        self.env = {
            key: value for key, value in os.environ.items()
            if key.upper() != 'PORT' and not key.upper().startswith('EIGHT_')
        }

    def cleanup_checkout(self, temporary):
        deadline = time.monotonic() + 5
        while True:
            try:
                temporary.cleanup()
                return
            except PermissionError as error:
                if error.winerror not in (5, 32) or time.monotonic() >= deadline:
                    raise
                time.sleep(0.05)

    def wait_for_child_exit(self, pid):
        from ctypes import wintypes

        kernel = ctypes.WinDLL('kernel32', use_last_error=True)
        kernel.OpenProcess.argtypes = (wintypes.DWORD, wintypes.BOOL, wintypes.DWORD)
        kernel.OpenProcess.restype = wintypes.HANDLE
        kernel.WaitForSingleObject.argtypes = (wintypes.HANDLE, wintypes.DWORD)
        kernel.WaitForSingleObject.restype = wintypes.DWORD
        kernel.CloseHandle.argtypes = (wintypes.HANDLE,)
        handle = kernel.OpenProcess(0x00100000, False, pid)  # SYNCHRONIZE
        if not handle:
            error = ctypes.get_last_error()
            if error == 87:  # The child already exited.
                return
            raise ctypes.WinError(error)
        try:
            self.assertEqual(kernel.WaitForSingleObject(handle, 5000), 0, 'Launcher child failed to exit')
        finally:
            kernel.CloseHandle(handle)

    def run_hidden(self, arguments, *, env=None):
        return subprocess.run(
            arguments, cwd=self.project, env=self.env if env is None else env,
            creationflags=subprocess.CREATE_NO_WINDOW, capture_output=True, encoding='utf-8',
            errors='replace', timeout=25, check=False,
        )

    def run_ps(self, command, *, env=None, success=True):
        result = self.run_hidden([
            str(self.powershell), '-NoLogo', '-NoProfile', '-NonInteractive',
            '-WindowStyle', 'Hidden', '-ExecutionPolicy', 'Bypass', '-Command',
            "[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false); " + command,
        ], env=env)
        if success:
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return result

    def install(self, restore=False):
        command = "& .\\scripts\\install-pwa-launcher.ps1 -ShortcutRoot (Join-Path $PWD.Path 'shortcuts')"
        return self.run_ps(command + (' -Restore' if restore else ''))

    def require_script_host(self):
        check = self.project / 'check.vbs'
        check.write_text('WScript.Quit 0\n', encoding='ascii')
        result = self.run_hidden([str(self.wscript.with_name('cscript.exe')), '//B', '//Nologo', str(check)])
        if result.returncode != 0:
            self.skipTest(f'Windows Script Host unavailable: {(result.stdout + result.stderr).strip()}')

    def shortcuts(self):
        return json.loads(self.run_ps(r"""
            $shell = New-Object -ComObject WScript.Shell
            $result = @{}
            Get-ChildItem -LiteralPath .\shortcuts -Recurse -File | ForEach-Object {
                $link = $shell.CreateShortcut($_.FullName)
                $result[$_.Directory.Name] = @($link.TargetPath, $link.Arguments, $link.Description)
            }
            $result | ConvertTo-Json -Compress
        """).stdout)

    def test_shortcuts_install_migrate_remain_idempotent_and_restore(self):
        args = '  --profile-directory="Profile 1"  --app-id=' + 'a' * 32 + ' --flag="café \\"quoted\\" %TEMP%"  '
        browser = self.project / 'chrome_proxy.exe'
        browser.touch()
        legacy_prefix = (
            f'-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass '
            f'-File "{self.project / "app-control.ps1"}" launch -BrowserPath '
        )
        targets = {
            'fresh': [str(browser), args],
            'legacy': [str(self.powershell), f'{legacy_prefix}"{browser}" -BrowserArgumentsBase64 {encoded(args)}'],
            'legacy-shim': [
                str(self.wscript),
                f'//B //Nologo "{self.project / "launch-pwa.vbs"}" {encoded(str(browser))} {encoded(args)}',
            ],
            'unrelated': [str(browser), '--profile-directory="Profile 1"'],
        }
        (self.project / 'links.json').write_text(json.dumps(targets), encoding='utf-8')
        self.run_ps(r"""
            $shell = New-Object -ComObject WScript.Shell
            $fixtures = Get-Content -LiteralPath .\links.json -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($fixture in $fixtures.PSObject.Properties) {
                $folder = New-Item -ItemType Directory -Path (Join-Path $PWD.Path ('shortcuts\' + $fixture.Name))
                $link = $shell.CreateShortcut((Join-Path $folder.FullName 'd8sleep.lnk'))
                $link.TargetPath = $fixture.Value[0]
                $link.Arguments = $fixture.Value[1]
                $link.Description = $fixture.Name
                $link.Save()
            }
        """)
        before = self.shortcuts()
        self.assertEqual(before['fresh'][1], args)
        self.install(restore=True)
        restored_legacy = self.shortcuts()
        self.assertEqual(restored_legacy['legacy'], [str(browser), args, 'legacy'])
        self.assertEqual(restored_legacy['legacy-shim'], [str(browser), args, 'legacy-shim'])
        self.assertEqual(restored_legacy['fresh'], before['fresh'])

        # Re-create the old links so install exercises both migrations too.
        self.run_ps(r"""
            $shell = New-Object -ComObject WScript.Shell
            $fixtures = Get-Content -LiteralPath .\links.json -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($name in @('legacy', 'legacy-shim')) {
                $link = $shell.CreateShortcut((Join-Path $PWD.Path ('shortcuts\' + $name + '\d8sleep.lnk')))
                $link.TargetPath = $fixtures.$name[0]
                $link.Arguments = $fixtures.$name[1]
                $link.Save()
            }
        """)
        self.install()
        installed = self.shortcuts()
        expected = f'//B //Nologo "{self.scripts / "launch-pwa.vbs"}" {encoded(str(browser))} {encoded(args)}'
        for name in ('fresh', 'legacy', 'legacy-shim'):
            self.assertEqual(Path(installed[name][0]), self.wscript)
            self.assertEqual(installed[name][1:], [expected, name])
        self.assertEqual(installed['unrelated'], before['unrelated'])
        self.assertEqual(self.install().stdout.count('Already configured'), 3)
        self.assertEqual(self.shortcuts(), installed)
        self.install(restore=True)
        self.assertEqual(self.shortcuts(), restored_legacy)

    def test_wscript_dispatches_encoded_arguments_to_its_own_checkout(self):
        self.require_script_host()
        (self.scripts / 'app-control.ps1').write_text(r"""
param($Action, $BrowserPathBase64, $BrowserArgumentsBase64)
$pending = Join-Path $PSScriptRoot 'captured.tmp'
$credentialCount = @(Get-ChildItem Env: | Where-Object Name -Like 'EIGHT_*').Count
[IO.File]::WriteAllLines($pending,
    [string[]]@($PID, $Action, $BrowserPathBase64, $BrowserArgumentsBase64, $credentialCount))
[IO.File]::Move($pending, (Join-Path $PSScriptRoot 'captured.txt'))
Start-Sleep -Milliseconds 250
""", encoding='ascii')
        browser = encoded(r'C:\Browser %TEMP%\msedge_proxy.exe')
        arguments = encoded('--profile-directory="Profile 1" %TEMP%')
        result = self.run_hidden([
            str(self.wscript), '//B', '//Nologo', str(self.scripts / 'launch-pwa.vbs'), browser, arguments,
        ], env={**self.env, 'EIGHT_EMAIL': 'fixture-email', 'eight_extra': 'fixture-extra'})
        self.assertEqual(result.returncode, 0)
        capture = self.scripts / 'captured.txt'
        deadline = time.monotonic() + 10
        while not capture.exists() and time.monotonic() < deadline:
            time.sleep(0.05)
        pid, *received = capture.read_text(encoding='utf-8').splitlines()
        self.wait_for_child_exit(int(pid))
        self.assertEqual(received, ['launch', browser, arguments, '0'])

    def python_sentinel(self):
        local = self.project / 'fake-local'
        candidates = local / 'Python' / 'bin'
        candidates.mkdir(parents=True)
        self.run_ps(r"""
            Add-Type -OutputAssembly (Join-Path $PWD.Path 'fake-local\Python\bin\python.exe') `
                -OutputType WindowsApplication -TypeDefinition @'
using System;
using System.IO;
public static class PythonSentinel {
    public static int Main(string[] args) {
        File.AppendAllText(Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "starts.txt"), args[0] + "\n");
        return args[0] == "-c" ? 0 : 17;
    }
}
'@
        """)
        self.env['LOCALAPPDATA'] = str(local)
        return candidates / 'starts.txt'

    def test_ready_launch_starts_no_python_processes(self):
        self.require_script_host()
        starts = self.python_sentinel()
        (self.project / 'capture.vbs').write_text(r"""
Dim fso, output, shell
Set fso = CreateObject("Scripting.FileSystemObject")
Set shell = CreateObject("WScript.Shell")
Set output = fso.CreateTextFile(fso.BuildPath(fso.GetParentFolderName(WScript.ScriptFullName), "browser.txt"), True, True)
output.WriteLine WScript.Arguments(0)
output.WriteLine WScript.Arguments(1)
output.WriteLine Len(shell.Environment("Process")("EIGHT_PASSWORD"))
output.WriteLine shell.Environment("Process")("D8SLEEP_TEST_MARKER")
output.Close
""", encoding='ascii')
        with manifest_server() as port:
            (self.project / '.env').write_text('PORT=malformed', encoding='utf-8')
            digits = ''.join(chr(ord(digit) + 0xFF10 - ord('0')) for digit in str(port))
            self.env['PORT'] = '+' + '_'.join(digits)
            self.env.update(EIGHT_PASSWORD='fixture-password', D8SLEEP_TEST_MARKER='kept')
            arguments = f'//B //Nologo "{self.project / "capture.vbs"}" "Profile 2" "café %TEMP%"'
            result = self.run_ps(
                "function New-Object { throw 'Unexpected launcher error dialog' }; "
                f"& .\\scripts\\app-control.ps1 launch -BrowserPathBase64 {encoded(str(self.wscript))} "
                f"-BrowserArgumentsBase64 {encoded(arguments)}"
            )
            self.assertIn('d8sleep is already running.', result.stdout)
        capture = self.project / 'browser.txt'
        deadline = time.monotonic() + 10
        while not capture.exists() and time.monotonic() < deadline:
            time.sleep(0.05)
        self.assertEqual(capture.read_text(encoding='utf-16').splitlines(), ['Profile 2', 'café %TEMP%', '0', 'kept'])
        self.assertFalse(starts.exists(), f'Unexpected Python starts: {starts.read_text() if starts.exists() else ""}')
        self.assertFalse(self.pid_file.exists())

    def test_port_file_precedence_and_child_exit(self):
        starts = self.python_sentinel()
        with manifest_server() as port:
            legacy = self.project / '.env'
            legacy.write_text(f"# PORT=1\n port = \"'{port}'\"\nPORT=2", encoding='utf-8-sig')
            ready = self.run_ps(r'& .\scripts\app-control.ps1 start')
            self.assertIn(f'http://localhost:{port}', ready.stdout)
            canonical = self.project / 'config' / '.env'
            canonical.parent.mkdir()
            legacy.replace(canonical)
            legacy.write_text('PORT=1\n', encoding='utf-8')
            self.assertIn(f'http://localhost:{port}', self.run_ps(r'& .\scripts\app-control.ps1 start').stdout)
            self.assertTrue(legacy.exists())
            for value in ('', 'invalid', '0', '65536'):
                with self.subTest(port=value):
                    result = self.run_ps(r'& .\scripts\app-control.ps1 start', env={**self.env, 'PORT': value}, success=False)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn('Set PORT to a number from 1 to 65535.', ' '.join(result.stderr.split()))
            self.assertFalse(starts.exists())

        with manifest_server(name='other service') as port:
            result = self.run_ps(r'& .\scripts\app-control.ps1 start', env={**self.env, 'PORT': str(port)}, success=False)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('exited before it was ready', ' '.join(result.stderr.split()))
        self.assertEqual(starts.read_text().splitlines(), ['-c', '-u'])
        self.assertFalse(self.pid_file.exists())

    def test_shared_port_matrix(self):
        fixture = ROOT / 'tests' / 'fixtures' / 'storage-ports.json'
        self.run_ps(r"""
$tokens = $null
$errors = $null
$launcher = Join-Path $PWD.Path 'scripts\app-control.ps1'
$ast = [Management.Automation.Language.Parser]::ParseFile($launcher, [ref]$tokens, [ref]$errors)
if ($errors) { throw $errors[0] }
# Load the production resolver and its setup without starting or probing a live server.
$source = [IO.File]::ReadAllText($launcher)
$dispatch = $ast.EndBlock.Statements[-1].Extent.StartOffset
[IO.File]::WriteAllText((Join-Path $PWD.Path 'scripts\test-port.ps1'),
    $source.Substring(0, $dispatch) + 'Get-ConfiguredPort')
""")
        paths = {
            'serverJson': self.project / 'config' / 'server.json',
            'legacyConfigEnv': self.project / 'config' / '.env',
            'legacyRootEnv': self.project / '.env',
        }
        (self.project / 'config').mkdir()
        self.env['PATH'] = str(Path(sys.executable).parent) + os.pathsep + self.env['PATH']
        for case in json.loads(fixture.read_text(encoding='utf-8')):
            with self.subTest(case=case['name']):
                for field, path in paths.items():
                    if field in case:
                        path.write_bytes(case[field].encode('utf-8'))
                    else:
                        path.unlink(missing_ok=True)
                env = self.env.copy()
                if 'processPort' in case:
                    env['PORT'] = case['processPort']
                result = self.run_ps(r'& .\scripts\test-port.ps1 start', env=env, success=False)
                if 'port' in case:
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(result.stdout.strip(), str(case['port']))
                else:
                    self.assertNotEqual(result.returncode, 0, result.stdout)
                    self.assertIn(case['error'], ' '.join(result.stderr.split()))

    def test_unsafe_legacy_paths_and_encoding_report_only_the_path(self):
        config = self.project / 'config'
        config.mkdir()
        legacy = config / '.env'
        target = self.project / 'legacy-target'
        target.mkdir()
        (self.project / '.env').write_text('PORT=8787', encoding='ascii')
        self.run_ps(r"""
            $target = Join-Path $PWD.Path 'legacy-target'
            $legacy = Join-Path $PWD.Path 'config\.env'
            New-Item -ItemType Junction -Path $legacy -Target $target | Out-Null
        """)
        try:
            redirected = self.run_ps(r'& .\scripts\app-control.ps1 start', success=False)
        finally:
            legacy.rmdir()
        legacy.write_bytes(b'EIGHT_PASSWORD=fixture-private\nPORT=8000\xff\n')
        unreadable = self.run_ps(r'& .\scripts\app-control.ps1 start', success=False)
        legacy.unlink()
        legacy.mkdir()
        directory = self.run_ps(r'& .\scripts\app-control.ps1 start', success=False)
        for result in (redirected, unreadable, directory):
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('Set PORT in config/.env to a number from 1 to 65535.', ' '.join(result.stderr.split()))
            self.assertNotIn('fixture-private', result.stdout + result.stderr)

    def test_ui_preserves_shortcut_arguments_working_directory_and_filters_environment(self):
        self.require_script_host()
        capture = self.project / 'ui.txt'
        (self.project / 'capture-ui.vbs').write_text(r"""
Dim files, shell, output
Set files = CreateObject("Scripting.FileSystemObject")
Set shell = CreateObject("WScript.Shell")
Set output = files.CreateTextFile(files.BuildPath(files.GetParentFolderName(WScript.ScriptFullName), "ui.txt"), True, True)
output.WriteLine WScript.Arguments(0)
output.WriteLine shell.CurrentDirectory
output.WriteLine Len(shell.Environment("Process")("EIGHT_CUSTOM"))
output.Close
""", encoding='ascii')
        self.env['EIGHT_CUSTOM'] = 'fixture-ui'
        self.run_ps(r"""
            $shell = New-Object -ComObject WScript.Shell
            $path = Join-Path $PWD.Path 'd8sleep.lnk'
            $link = $shell.CreateShortcut($path)
            $link.TargetPath = Join-Path $env:SystemRoot 'System32\wscript.exe'
            $link.Arguments = '//B //Nologo "' + (Join-Path $PWD.Path 'capture-ui.vbs') + '" "Profile 7"'
            $link.WorkingDirectory = Join-Path $PWD.Path 'scripts'
            $link.Save()
            function Get-ChildItem { [pscustomobject]@{ FullName = $path } }
            & .\scripts\app-control.ps1 ui
            if ($env:EIGHT_CUSTOM -ne 'fixture-ui') { throw 'Parent environment changed' }
        """)
        deadline = time.monotonic() + 10
        while not capture.exists() and time.monotonic() < deadline:
            time.sleep(0.05)
        self.assertEqual(capture.read_text(encoding='utf-16').splitlines(), ['Profile 7', str(self.scripts), '0'])

    def test_pid_migration_moves_old_only_and_keeps_conflicts(self):
        old_pid = self.project / '.d8sleep.pid'
        with manifest_server() as port:
            env = {**self.env, 'PORT': str(port)}
            command = r'& .\scripts\app-control.ps1 start'
            self.assertNotIn('Moved ', self.run_ps(command, env=env).stdout)
            self.assertFalse(self.pid_file.exists())

            old_pid.write_bytes(b'111')
            self.assertIn('Moved ', self.run_ps(command, env=env).stdout)
            self.assertFalse(old_pid.exists())
            self.assertEqual(self.pid_file.read_bytes(), b'111')

            old_pid.write_bytes(b'222')
            self.assertNotIn('Moved ', self.run_ps(command, env=env).stdout)
            self.assertEqual(old_pid.read_bytes(), b'222')
            self.assertEqual(self.pid_file.read_bytes(), b'111')

    def test_stop_can_use_migrated_pid_for_old_server_entry(self):
        old_pid = self.project / '.d8sleep.pid'
        old_pid.write_bytes(b'111')
        result = self.run_ps(r"""
            function Get-CimInstance {
                param($Name, $Filter)
                if ($Filter -ne 'ProcessId = 111') { throw 'Unexpected PID' }
                [pscustomobject]@{
                    Name = 'python.exe'
                    CommandLine = 'python.exe "' + (Join-Path $PWD.Path 'server-start.py') + '" --managed-logs'
                    ProcessId = 111
                }
            }
            function Stop-Process {
                param($Id, $ErrorAction)
                if ($Id -ne 111) { throw 'Unexpected PID' }
                Write-Host "fixture stopped $Id"
            }
            & .\scripts\app-control.ps1 stop
        """)
        self.assertIn('fixture stopped 111', result.stdout)
        self.assertFalse(old_pid.exists())
        self.assertFalse(self.pid_file.exists())

    def test_server_import_failure_appends_to_error_log(self):
        self.env['PATH'] = str(Path(sys.executable).parent) + os.pathsep + self.env['PATH']
        (self.src / 'server.py').write_text('import missing_d8sleep_test_module\n', encoding='ascii')
        error_log = self.logs / 'd8sleep-server-error.log'
        (self.project / '.d8sleep-server-error.log').write_bytes(b'Previous stderr\n')
        with manifest_server(name='different app') as port:
            result = self.run_ps(r'& .\scripts\app-control.ps1 start', env={**self.env, 'PORT': str(port)}, success=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('exited before it was ready', ' '.join(result.stderr.split()))
        self.assertFalse(self.pid_file.exists())
        content = error_log.read_text(encoding='utf-8')
        self.assertTrue(content.startswith('Previous stderr\n'))
        self.assertIn("ModuleNotFoundError: No module named 'missing_d8sleep_test_module'", content)

    def test_cold_start_waits_for_the_manifest_before_recording_the_pid(self):
        with socket.socket() as listener:
            listener.bind(('127.0.0.1', 0))
            port = listener.getsockname()[1]
        self.env['PORT'] = str(port)
        self.env.update(EIGHT_EMAIL='fixture-email', eight_extra='fixture-extra')
        self.env['PATH'] = str(Path(sys.executable).parent) + os.pathsep + self.env['PATH']
        (self.src / 'server.py').write_text(r"""
import os
import time
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path


assert not any(name.startswith('EIGHT_') for name in os.environ)


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path != '/manifest.webmanifest':
            self.send_error(404)
            return
        body = b'{"name":"d8sleep","id":"/"}'
        Path('manifest-served').touch()
        self.send_response(200)
        self.send_header('Content-Type', 'application/manifest+json')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)


time.sleep(2.5)
deadline = time.monotonic() + 15
with HTTPServer(('127.0.0.1', int(os.environ['PORT'])), Handler) as server:
    server.timeout = 0.2
    while not Path('stop-fixture').exists() and time.monotonic() < deadline:
        server.handle_request()
Path('fixture-stopped').touch()
""", encoding='ascii')
        stopped = self.project / 'fixture-stopped'
        try:
            result = self.run_ps(r'& .\scripts\app-control.ps1 start')
            self.assertTrue((self.project / 'manifest-served').exists())
            self.assertFalse(stopped.exists(), 'The launcher waited for the server to exit')
            pid = int(self.pid_file.read_text(encoding='ascii'))
            self.assertIn(f'd8sleep started (PID {pid}).', result.stdout)
        finally:
            (self.project / 'stop-fixture').touch()
            deadline = time.monotonic() + 4
            while not stopped.exists() and time.monotonic() < deadline:
                time.sleep(0.05)

    def test_managed_restart_keeps_logs_and_archives_old_sessions_at_startup(self):
        for name in ('eight.py', 'fsutil.py', 'retention.py'):
            shutil.copy2(ROOT / 'src' / name, self.src / name)
        shutil.copy2(ROOT / 'src' / 'server.py', self.src / 'app_server.py')
        (self.src / 'server.py').write_text(r"""
import sys
import threading
import time
from pathlib import Path
from . import app_server as server


class FixtureServer(server.IdleServer):
    def serve_until_idle(self):
        def stop():
            deadline = time.monotonic() + 15
            while not Path('stop-fixture').exists() and time.monotonic() < deadline:
                time.sleep(0.05)
            self.shutdown()

        threading.Thread(target=stop, daemon=True).start()
        super().serve_until_idle()


server.IdleServer = FixtureServer
server.main(managed_logs='--managed-logs' in sys.argv[1:])
print('fixture shutdown', file=sys.stderr)
Path('fixture-stopped').touch()
""", encoding='ascii')
        shutil.copytree(ROOT / 'static', self.project / 'static')
        self.env = {key: value for key, value in self.env.items() if not key.upper().startswith('EIGHT_')}
        self.env['PATH'] = str(Path(sys.executable).parent) + os.pathsep + self.env['PATH']
        with socket.socket() as listener:
            listener.bind(('127.0.0.1', 0))
            port = listener.getsockname()[1]
        config = self.project / 'config'
        config.mkdir()
        (config / 'server.json').write_text(json.dumps({'port': port}), encoding='utf-8')

        out = self.logs / 'd8sleep-server.log'
        err = self.logs / 'd8sleep-server-error.log'
        (self.project / '.d8sleep-server.log').write_bytes(b'Previous stdout\n')
        (self.project / '.d8sleep-server-error.log').write_bytes(b'Previous stderr\n')
        sessions = self.project / 'data' / 'sessions'
        sessions.mkdir(parents=True)
        original = sessions / ('left-2024-01-01T000000Z-' + 'a' * 64 + '.json')
        original.write_bytes(b'{"score": 84}')
        for _ in range(2):
            stop = self.project / 'stop-fixture'
            stopped = self.project / 'fixture-stopped'
            try:
                self.assertIn('d8sleep started', self.run_ps(r'& .\scripts\app-control.ps1 start').stdout)
                self.assertFalse(stopped.exists(), 'The launcher waited for the server to exit')
                deadline = time.monotonic() + 4
                while original.exists() and time.monotonic() < deadline:
                    time.sleep(0.05)
                self.assertFalse(original.exists())
            finally:
                stop.touch()
                deadline = time.monotonic() + 5
                while not stopped.exists() and time.monotonic() < deadline:
                    time.sleep(0.05)
                self.assertTrue(stopped.exists())
                pid_file = self.pid_file
                if pid_file.exists():
                    self.wait_for_child_exit(int(pid_file.read_text(encoding='ascii')))
                    pid_file.unlink()
                stop.unlink()
                stopped.unlink()

        self.assertTrue((sessions.parent / 'archive' / 'sessions-2024.zip').exists())
        self.assertTrue(out.read_bytes().startswith(b'Previous stdout\n'))
        self.assertEqual(out.read_bytes().count(f'd8sleep: http://localhost:{port}'.encode()), 2)
        self.assertEqual(err.read_bytes(), b'Previous stderr\nfixture shutdown\nfixture shutdown\n')
