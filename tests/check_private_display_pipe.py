"""Verify private acknowledgment pipe EOF while both launcher children are alive."""
import argparse
from contextlib import closing
import ctypes as ct
from ctypes import wintypes as wt
import msvcrt
import os
from pathlib import Path
import socket
import subprocess

from playwright.sync_api import expect, sync_playwright

from check_desktop_launch_browser import fixture_for, state_of, wait_for
from test_windows_launcher import encoded, manifest_server

kernel = ct.WinDLL("kernel32", use_last_error=True)
kernel.PeekNamedPipe.argtypes = (wt.HANDLE, ct.c_void_p, wt.DWORD, ct.c_void_p,
                               ct.POINTER(wt.DWORD), ct.c_void_p)
kernel.PeekNamedPipe.restype = wt.BOOL
kernel.OpenProcess.argtypes = (wt.DWORD, wt.BOOL, wt.DWORD)
kernel.OpenProcess.restype = wt.HANDLE
kernel.WaitForSingleObject.argtypes = (wt.HANDLE, wt.DWORD)
kernel.WaitForSingleObject.restype = wt.DWORD
kernel.CloseHandle.argtypes = (wt.HANDLE,)


def is_alive(pid):
    handle = kernel.OpenProcess(0x00100000, False, pid)  # SYNCHRONIZE
    if not handle:
        if ct.get_last_error() == 87:  # PID already gone
            return False
        raise ct.WinError(ct.get_last_error())
    try:
        return kernel.WaitForSingleObject(handle, 0) == 258  # WAIT_TIMEOUT
    finally:
        kernel.CloseHandle(handle)


def unread_bytes(stream):
    available = wt.DWORD()
    if kernel.PeekNamedPipe(msvcrt.get_osfhandle(stream.fileno()), None, 0, None, ct.byref(available), None):
        return available.value
    error = ct.get_last_error()
    if error not in (109, 233):  # ERROR_BROKEN_PIPE, ERROR_PIPE_NOT_CONNECTED
        raise ct.WinError(error)
    return None


def pipe_eof(stream):
    remaining = unread_bytes(stream)
    assert remaining in (0, None), "Unexpected output remains in the display pipe"
    return remaining is None


def configure(fixture, source, port, installed):
    candidate, args = fixture.app_arguments("127.0.0.1", port)
    candidate.unlink()
    fixture.env["D8SLEEP_FIXTURE_BROWSER"] = str(candidate)
    fixture.env["D8SLEEP_FIXTURE_ROOT"] = str(fixture.project)
    fixture.run_ps(r'''
        Add-Type -OutputAssembly $env:D8SLEEP_FIXTURE_BROWSER -OutputType WindowsApplication -TypeDefinition @"
using System;
using System.Diagnostics;
using System.IO;
using System.Threading;
public static class BrowserSurrogate {
    public static int Main(string[] args) {
        var root = Environment.GetEnvironmentVariable("D8SLEEP_FIXTURE_ROOT");
        File.WriteAllText(Path.Combine(root, "browser.pid"), Process.GetCurrentProcess().Id.ToString());
        for (int i = 0; i < 1000; i++) {
            if (File.Exists(Path.Combine(root, "stop-browser"))) return 0;
            Thread.Sleep(50);
        }
        return 0;
    }
}
"@
    ''')
    controller = source.read_text(encoding="utf-8-sig")
    controller = controller.replace(
        "@([Environment]::GetFolderPath('Programs'), [Environment]::GetFolderPath('DesktopDirectory'))",
        "@((Join-Path $projectDir 'shortcuts'))",
    )
    if not installed:
        # Keep the production launch helper and Start-Process. Replace only
        # the last-mile URL association to avoid opening the operator browser.
        before = "\n} else {\n    Start-Process @options\n}\n'@"
        after = (
            "\n} else {\n"
            "    if ($request.Path -notmatch '^http://127\\.0\\.0\\.1:\\d+/$') { throw 'Expected a verified fallback URL' }\n"
            "    $options.FilePath = $env:D8SLEEP_FIXTURE_BROWSER\n"
            "    Start-Process @options\n}\n'@"
        )
        assert controller.count(before) == 1
        controller = controller.replace(before, after)
    destination = fixture.scripts / "app-control.ps1"
    destination.write_text(controller, encoding="utf-8")
    return [str(fixture.powershell), "-NoProfile", "-NonInteractive", "-WindowStyle", "Hidden",
            "-ExecutionPolicy", "Bypass", "-File", str(destination), "launch", "-FromShortcut",
            "-AwaitDisplay", "-BrowserPathBase64", encoded(str(candidate)), "-BrowserArgumentsBase64", encoded(args)]


def check(fixture, source, chromium, port, installed, close_browser_first, legacy_stdout):
    command = configure(fixture, source, port, installed)
    stop = fixture.project / "stop-browser"
    pid_file = fixture.project / "browser.pid"
    options = {"cwd": fixture.project, "env": fixture.env, "stdin": subprocess.DEVNULL,
               "stderr": subprocess.DEVNULL, "creationflags": subprocess.CREATE_NO_WINDOW}
    if legacy_stdout:
        controller = subprocess.Popen(command, stdout=subprocess.PIPE, **options)
        reader = controller.stdout
    else:
        read_fd, write_fd = os.pipe()
        reader = os.fdopen(read_fd, "rb")
        try:
            writer = msvcrt.get_osfhandle(write_fd)
            os.set_handle_inheritable(writer, True)
            options["env"] = {**fixture.env, "D8SLEEP_DISPLAY_PIPE": str(writer)}
            startup = subprocess.STARTUPINFO(lpAttributeList={"handle_list": [writer]})
            controller = subprocess.Popen(command, stdout=subprocess.DEVNULL, startupinfo=startup, **options)
        except BaseException:
            reader.close()
            raise
        finally:
            os.close(write_fd)
    try:
        browser_pid = int(wait_for(lambda: pid_file.read_text().strip() if pid_file.exists() else None))
        state = state_of(fixture)
        assert (state["port"] == port) == installed
        url = f'http://127.0.0.1:{state["port"]}/'
        with sync_playwright() as playwright:
            with playwright.chromium.launch(headless=True, executable_path=chromium) as browser:
                page = browser.new_page()
                page.goto(url)
                expect(page.locator("#control")).to_be_visible()
                assert controller.wait(timeout=20) == 0
                expected = b"D8SLEEP_DISPLAYED\r\n"
                assert unread_bytes(reader) == len(expected), "The controller did not write exactly one acknowledgment"
                assert reader.read(len(expected)) == expected
                assert is_alive(state["pid"]) and is_alive(browser_pid)
                assert pipe_eof(reader), "Acknowledgment pipe lacked EOF while both children were alive"
                page.close()
        if close_browser_first:
            stop.touch()
            wait_for(lambda: not is_alive(browser_pid))
            assert is_alive(state["pid"]) and pipe_eof(reader)
            fixture.assert_desktop_exits(state)
        else:
            fixture.assert_desktop_exits(state)
            assert is_alive(browser_pid) and pipe_eof(reader)
            stop.touch()
            wait_for(lambda: not is_alive(browser_pid))
        print(f"{'installed PWA' if installed else 'fallback URL'}: EOF with both alive; "
              f"{'browser' if close_browser_first else 'server'} stopped first", flush=True)
    finally:
        stop.touch()
        if controller.poll() is None:
            controller.wait(timeout=25)
        reader.close()
        if pid_file.exists() and pid_file.read_text().strip():
            wait_for(lambda: not is_alive(int(pid_file.read_text())))


def cases(options, port, installed):
    for browser_first in (True, False):
        fixture = fixture_for(port)
        try:
            check(fixture, options.controller, options.chromium, port, installed, browser_first, options.legacy_stdout)
        finally:
            assert fixture.doCleanups()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--chromium", required=True)
    parser.add_argument("--controller", type=Path, default=Path(__file__).resolve().parents[1] / "scripts/app-control.ps1")
    parser.add_argument("--legacy-stdout", action="store_true", help="Reproduce the original stdout transport")
    parser.add_argument("--mode", choices=("installed", "fallback", "both"), default="both")
    options = parser.parse_args()
    if options.mode in ("installed", "both"):
        with closing(socket.socket()) as listener:
            listener.bind(("127.0.0.1", 0))
            free = listener.getsockname()[1]
        cases(options, free, True)
    if options.mode in ("fallback", "both"):
        with manifest_server() as occupied:
            cases(options, occupied, False)


if __name__ == "__main__":
    main()
