"""Exercise the Windows desktop launcher with a disposable shortcut and headless Chromium."""
import argparse
import ctypes
from ctypes import wintypes
import json
import os
import socket
import time
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from pathlib import Path

from playwright.sync_api import expect, sync_playwright

import test_windows_launcher as windows


def wait_for(predicate, timeout=15):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        value = predicate()
        if value:
            return value
        time.sleep(0.025)
    raise AssertionError("Timed out waiting for the desktop fixture")


def shortcut(fixture, port, *, installed=False):
    browser, args = fixture.app_arguments("127.0.0.1", port)
    if not installed:
        browser = fixture.project / "uninstalled.exe"
    shim = fixture.scripts / "launch-pwa.vbs"
    command_args = f'//B //Nologo "{shim}" {windows.encoded(str(browser))} {windows.encoded(args)}'
    (fixture.project / "shortcut.json").write_text(
        json.dumps({"target": str(fixture.wscript), "args": command_args}), encoding="utf-8")
    fixture.run_ps(r"""
        $recipe = Get-Content -LiteralPath .\shortcut.json -Raw | ConvertFrom-Json
        $shell = New-Object -ComObject WScript.Shell
        $link = $shell.CreateShortcut((Join-Path $PWD.Path 'd8sleep.lnk'))
        $link.TargetPath = $recipe.target
        $link.Arguments = $recipe.args
        $link.WindowStyle = 7
        $link.Save()
    """)
    fixture.env["PORT"] = str(port)


def click(fixture):
    # Invoke the isolated link through Windows shell activation, without
    # including an extra PowerShell measurement wrapper in the timing.
    execute = ctypes.WinDLL("shell32", use_last_error=True).ShellExecuteW
    execute.argtypes = (wintypes.HWND, wintypes.LPCWSTR, wintypes.LPCWSTR,
                        wintypes.LPCWSTR, wintypes.LPCWSTR, ctypes.c_int)
    execute.restype = wintypes.HINSTANCE
    link = fixture.project / "d8sleep.lnk"
    assert link.is_file()
    shell_env = fixture.env
    # The fixture authoring process supplies a fake LOCALAPPDATA and port.
    # ShellExecute inherits from this isolated verification process only.
    keys = ("LOCALAPPDATA", "PORT", "PATH", "FIXTURE_PYTHON")
    previous = {key: os.environ.get(key) for key in keys}
    try:
        os.environ.update({key: shell_env[key] for key in keys})
        result = execute(None, "open", str(link), None, str(fixture.project), 0)
        assert result and result > 32, result
    finally:
        for key, value in previous.items():
            if value is None:
                os.environ.pop(key, None)
            else:
                os.environ[key] = value


def browser_target(fixture, count=1):
    targets = fixture.project / "browser.jsonl"
    wait_for(lambda: targets.is_file() and len(fixture.browser_targets()) >= count)
    return fixture.browser_targets()[-1][0]


def launcher_phase(fixture, state):
    return fixture.desktop_request(state, "/api/desktop-ready", headers={"X-D8Sleep-Launcher": "1"})[1]["phase"]


def capture(page, screenshots, name):
    if screenshots:
        page.screenshot(path=screenshots / (name + ".png"), animations="disabled")


def fixture_for(port, *, installed=False):
    fixture = windows.WindowsLauncherTests()
    fixture.setUp()
    try:
        fixture.require_script_host()
        fixture.setup_desktop_fixture()
        fixture.setup_python_forwarder()
        shortcut(fixture, port, installed=installed)
        return fixture
    except BaseException:
        fixture.doCleanups()
        raise


def state_of(fixture):
    return json.loads(fixture.desktop_state.read_text(encoding="utf-8"))


def assert_guarded(fixture, state):
    assert fixture.desktop_request(state, "/api/desktop-startup")[0] == 403
    assert fixture.desktop_request(state, "/api/desktop-ready")[0] == 403
    assert fixture.desktop_request(state, "/api/status")[0] == 503
    assert fixture.desktop_request(state, "/api/prefs")[0] == 503
    origin = f'http://127.0.0.1:{state["port"]}'
    headers = {"Origin": origin, "Content-Type": "application/json"}
    assert fixture.desktop_request(state, "/api/power", method="POST", headers=headers, body="{}")[0] == 503
    assert fixture.desktop_request(state, "/api/desktop-activation", method="POST",
                                   headers={**headers, "X-D8Sleep-Launcher": "1"})[0] == 403


def check_cold_and_reuse(playwright, args):
    # Hold the configured port. The shortcut records an installed app for this
    # origin, but the controller must choose the verified fallback URL.
    with windows.manifest_server() as port:
        fixture = fixture_for(port, installed=True)
        pause = fixture.project / "pause-startup"
        pause.touch()
        try:
            started = time.monotonic()
            click(fixture)
            url = browser_target(fixture)
            dispatch = time.monotonic()
            state = state_of(fixture)
            assert url == f'http://127.0.0.1:{state["port"]}/'
            assert state["port"] != port and launcher_phase(fixture, state) == "starting"
            assert_guarded(fixture, state)
            with playwright.chromium.launch(headless=True, executable_path=args.chromium) as browser:
                with browser.new_context(viewport={"width": 760, "height": 560}) as context:
                    page = context.new_page()
                    page.goto(url)
                    expect(page.get_by_role("heading", name="Starting d8sleep…")).to_be_visible()
                    session = context.new_cdp_session(page)
                    wait_for(lambda: session.send("Runtime.evaluate", {
                        "expression": "performance.getEntriesByName('first-contentful-paint').length",
                        "returnByValue": True,
                    })["result"].get("value"))
                    first_paint = time.monotonic()
                    capture(page, args.screenshots, "desktop-loading")
                    pause.unlink()
                    expect(page.locator("#control")).to_be_visible(timeout=15000)
                    ready = time.monotonic()
                    # Wait for the dashboard page's own connection to open.
                    wait_for(lambda: session.send("Runtime.evaluate", {
                        "expression": "performance.getEntriesByName(location.origin + '/api/idle').length",
                        "returnByValue": True,
                    })["result"].get("value"))
                    assert len(context.pages) == 1
                    print(f"occupied port cold shortcut: dispatch {(dispatch-started)*1000:.0f} ms, "
                          f"first headless paint {(first_paint-started)*1000:.0f} ms, "
                          f"ready {(ready-started)*1000:.0f} ms (startup paused for assertions)", flush=True)

                    # Each click reaches the controller; its reservation must
                    # suppress shell activation for the live browser page.
                    warm = time.monotonic()
                    fixture.run_ps(r"& .\scripts\app-control.ps1 ui")
                    print(f"warm verified reuse: {(time.monotonic()-warm)*1000:.0f} ms", flush=True)
                    assert len(fixture.browser_targets()) == 1
                    burst = time.monotonic()
                    with ThreadPoolExecutor(max_workers=5) as pool:
                        list(pool.map(lambda _: fixture.run_ps(r"& .\scripts\app-control.ps1 ui"), range(5)))
                    assert len(fixture.browser_targets()) == 1 and state_of(fixture) == state
                    print(f"five warm launches: {(time.monotonic()-burst)*1000:.0f} ms; "
                          "one shell activation and one server", flush=True)

                    page.close()
                    reopened = time.monotonic()
                    fixture.run_ps(r"& .\scripts\app-control.ps1 ui")
                    assert browser_target(fixture, 2) == url
                    tab = context.new_page()
                    tab.goto(url)
                    expect(tab.locator("#control")).to_be_visible()
                    assert len(context.pages) == 1 and state_of(fixture) == state
                    print(f"close and reopen: {(time.monotonic()-reopened)*1000:.0f} ms through ready paint", flush=True)
        finally:
            assert fixture.doCleanups()


def check_failed_start(playwright, args):
    with closing(socket.socket()) as listener:
        listener.bind(("127.0.0.1", 0))
        port = listener.getsockname()[1]
    fixture = fixture_for(port)
    marker = fixture.project / "fail-startup"
    marker.touch()
    try:
        started = time.monotonic()
        click(fixture)
        url = browser_target(fixture)
        state = state_of(fixture)
        assert_guarded(fixture, state)
        with playwright.chromium.launch(headless=True, executable_path=args.chromium) as browser:
            context = browser.new_context(viewport={"width": 760, "height": 560},
                                          permissions=["clipboard-read", "clipboard-write"])
            page = context.new_page()
            page.goto(url)
            failure = page.get_by_role("heading", name="Couldn't start d8sleep")
            expect(failure).to_be_visible()
            print(f"forced failure visible: {(time.monotonic()-started)*1000:.0f} ms", flush=True)
            expect(page.locator("body")).not_to_contain_text("fixture diagnostic")
            expect(page.locator("body")).not_to_contain_text("d8sleep-server-error.log")
            page.get_by_role("button", name="Copy log path").click()
            assert page.evaluate("navigator.clipboard.readText()") == "data/logs/d8sleep-server-error.log"
            capture(page, args.screenshots, "desktop-error")
            attempts = fixture.project / "startup-attempts"
            before = attempts.read_text()
            requested = []
            page.on("request", lambda request: requested.append((request.method, request.url)))
            for _ in range(3):
                with page.expect_response("**/api/desktop-startup"):
                    page.get_by_role("button", name="Check again").click()
            assert requested and all(method == "GET" and path == url + "api/desktop-startup"
                                     for method, path in requested)
            assert attempts.read_text() == before and state_of(fixture) == state
            assert len(fixture.browser_targets()) == 1
            marker.unlink()
            fixture.run_ps(r"& .\scripts\app-control.ps1 ui")
            expect(page.locator("#control")).to_be_visible(timeout=15000)
            assert len(fixture.browser_targets()) == 1 and len(context.pages) == 1
            assert len(attempts.read_text()) > len(before) and state_of(fixture) == state
            context.close()
        fixture.assert_desktop_exits(state)
        print("Check again only reads status. Shortcut retry used the existing window; closing it left no child.", flush=True)
    finally:
        assert fixture.doCleanups()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--chromium", required=True)
    parser.add_argument("--screenshots", type=Path)
    args = parser.parse_args()
    if args.screenshots:
        args.screenshots.mkdir(parents=True, exist_ok=True)
    with sync_playwright() as playwright:
        check_cold_and_reuse(playwright, args)
        check_failed_start(playwright, args)


if __name__ == "__main__":
    main()
