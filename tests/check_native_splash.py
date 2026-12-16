"""Run the native launcher on a private Windows desktop without changing the input desktop."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import ctypes as ct
from datetime import datetime
from ctypes import wintypes as wt
from pathlib import Path
import json
import shutil
import socket
import time
import uuid

from PIL import Image
from playwright.sync_api import expect, sync_playwright

from check_desktop_launch_browser import fixture_for, state_of, wait_for
from test_windows_launcher import encoded, manifest_server

user = ct.WinDLL("user32", use_last_error=True)
kernel = ct.WinDLL("kernel32", use_last_error=True)
gdi = ct.WinDLL("gdi32", use_last_error=True)


def signature(library, name, result, *args):
    function = getattr(library, name)
    function.restype, function.argtypes = result, args
    return function


CALLBACK = ct.WINFUNCTYPE(wt.BOOL, wt.HWND, wt.LPARAM)
create_desktop = signature(user, "CreateDesktopW", wt.HANDLE, wt.LPCWSTR, wt.LPCWSTR,
                           ct.c_void_p, wt.DWORD, wt.DWORD, ct.c_void_p)
close_desktop = signature(user, "CloseDesktop", wt.BOOL, wt.HANDLE)
set_thread_desktop = signature(user, "SetThreadDesktop", wt.BOOL, wt.HANDLE)
set_thread_dpi = signature(user, "SetThreadDpiAwarenessContext", wt.HANDLE, wt.HANDLE)
enum_windows = signature(user, "EnumDesktopWindows", wt.BOOL, wt.HANDLE, CALLBACK, wt.LPARAM)
class_name = signature(user, "GetClassNameW", ct.c_int, wt.HWND, wt.LPWSTR, ct.c_int)
window_text = signature(user, "GetWindowTextW", ct.c_int, wt.HWND, wt.LPWSTR, ct.c_int)
window_visible = signature(user, "IsWindowVisible", wt.BOOL, wt.HWND)
get_prop = signature(user, "GetPropW", wt.HANDLE, wt.HWND, wt.LPCWSTR)
post_message = signature(user, "PostMessageW", wt.BOOL, wt.HWND, wt.UINT, wt.WPARAM, wt.LPARAM)
ticks = signature(kernel, "GetTickCount64", ct.c_ulonglong)
close_handle = signature(kernel, "CloseHandle", wt.BOOL, wt.HANDLE)
get_rectangle = signature(user, "GetClientRect", wt.BOOL, wt.HWND, ct.POINTER(wt.RECT))
get_dc = signature(user, "GetDC", wt.HDC, wt.HWND)
release_dc = signature(user, "ReleaseDC", ct.c_int, wt.HWND, wt.HDC)
print_window = signature(user, "PrintWindow", wt.BOOL, wt.HWND, wt.HDC, wt.UINT)
create_dc = signature(gdi, "CreateCompatibleDC", wt.HDC, wt.HDC)
delete_dc = signature(gdi, "DeleteDC", wt.BOOL, wt.HDC)
select_object = signature(gdi, "SelectObject", wt.HANDLE, wt.HDC, wt.HANDLE)
delete_object = signature(gdi, "DeleteObject", wt.BOOL, wt.HANDLE)


class StartupInfo(ct.Structure):
    _fields_ = [
        ("cb", wt.DWORD), ("reserved", wt.LPWSTR), ("desktop", wt.LPWSTR), ("title", wt.LPWSTR),
        ("x", wt.DWORD), ("y", wt.DWORD), ("width", wt.DWORD), ("height", wt.DWORD),
        ("columns", wt.DWORD), ("rows", wt.DWORD), ("fill", wt.DWORD), ("flags", wt.DWORD),
        ("show", wt.WORD), ("size", wt.WORD), ("reserved_bytes", ct.c_void_p),
        ("in", wt.HANDLE), ("out", wt.HANDLE), ("err", wt.HANDLE),
    ]


class ProcessInfo(ct.Structure):
    _fields_ = [("process", wt.HANDLE), ("thread", wt.HANDLE), ("pid", wt.DWORD), ("tid", wt.DWORD)]


class BitmapInfo(ct.Structure):
    _fields_ = [
        ("size", wt.DWORD), ("width", wt.LONG), ("height", wt.LONG), ("planes", wt.WORD),
        ("bits", wt.WORD), ("compression", wt.DWORD), ("image_size", wt.DWORD),
        ("x_pixels", wt.LONG), ("y_pixels", wt.LONG), ("colors", wt.DWORD), ("important_colors", wt.DWORD),
    ]


create_process = signature(kernel, "CreateProcessW", wt.BOOL, wt.LPCWSTR, wt.LPWSTR, ct.c_void_p, ct.c_void_p,
                           wt.BOOL, wt.DWORD, ct.c_void_p, wt.LPCWSTR, ct.POINTER(StartupInfo), ct.POINTER(ProcessInfo))
create_dib = signature(gdi, "CreateDIBSection", wt.HANDLE, wt.HDC, ct.POINTER(BitmapInfo), wt.UINT,
                       ct.POINTER(ct.c_void_p), wt.HANDLE, wt.DWORD)


def screenshot(window, filename):
    if not filename:
        return
    frame = wt.RECT()
    assert get_rectangle(window, ct.byref(frame))
    width, height = frame.right, frame.bottom
    original = get_dc(window)
    memory = create_dc(original)
    pixels = ct.c_void_p()
    info = BitmapInfo(ct.sizeof(BitmapInfo), width, -height, 1, 32, 0)
    bitmap = create_dib(memory, ct.byref(info), 0, ct.byref(pixels), None, 0)
    selected = select_object(memory, bitmap)
    try:
        assert print_window(window, memory, 1)
        image = Image.frombytes("RGB", (width, height), ct.string_at(pixels, width * height * 4), "raw", "BGRX")
        # A capture from a detached desktop must contain the actual card, not a blank bitmap.
        assert len(image.getcolors(width * height)) > 10
        image.save(filename)
    finally:
        select_object(memory, selected)
        delete_object(bitmap)
        delete_dc(memory)
        release_dc(window, original)


class PrivateDesktop:
    def __init__(self):
        self.name = "d8sleep-splash-test-" + uuid.uuid4().hex
        self.handle = create_desktop(self.name, None, None, 0, 0x1FF, None)
        if not self.handle:
            raise ct.WinError(ct.get_last_error())

    def windows(self):
        result = []

        @CALLBACK
        def accept(window, _):
            name = ct.create_unicode_buffer(96)
            class_name(window, name, len(name))
            if name.value == "d8sleepNativeSplash" and window_visible(window):
                result.append(window)
            return True

        enum_windows(self.handle, accept, 0)
        return result

    def click(self, fixture):
        shell = fixture.wscript
        driver = fixture.project / "native-click.vbs"
        link = fixture.project / "d8sleep-native.lnk"
        command = ct.create_unicode_buffer(f'"{shell}" //B //Nologo "{driver}" "{link}"')
        items = sorted(fixture.env.items(), key=lambda item: item[0].casefold())
        env = ct.create_unicode_buffer("\0".join(f"{key}={value}" for key, value in items) + "\0\0")
        startup = StartupInfo(cb=ct.sizeof(StartupInfo), desktop=self.name)
        process = ProcessInfo()
        start = ticks()
        if not create_process(str(shell), command, None, None, False, 0x08000400, ct.byref(env),
                              str(fixture.project), ct.byref(startup), ct.byref(process)):
            raise ct.WinError(ct.get_last_error())
        close_handle(process.thread)
        close_handle(process.process)
        return start

    def painted(self):
        windows = self.windows()
        assert len(windows) <= 1
        if windows:
            paint = get_prop(windows[0], "d8sleepFirstPaint")
            if paint:
                return windows[0], paint
        return None

    def capture(self, window, filename):
        if not filename:
            return
        def capture_on_desktop():
            if not set_thread_desktop(self.handle):
                raise ct.WinError(ct.get_last_error())
            set_thread_dpi(ct.c_void_p(-4))  # capture the physical pixel dimensions from the private desktop
            screenshot(window, filename)
        with ThreadPoolExecutor(max_workers=1) as pool:
            pool.submit(capture_on_desktop).result()

    def close(self):
        for window in self.windows():
            post_message(window, 0x0010, 0, 0)
        wait_for(lambda: not self.windows(), timeout=5)
        close_desktop(self.handle)


def make_link(fixture, executable, fields=()):
    native = fixture.project / "bin" / "d8sleep-splash.exe"
    native.parent.mkdir(exist_ok=True)
    if not native.exists():
        shutil.copy2(executable, native)
    recipe = {"target": str(native), "args": " ".join(fields)}
    (fixture.project / "native-shortcut.json").write_text(json.dumps(recipe), encoding="utf-8")
    (fixture.project / "native-click.vbs").write_text(
        'Set shell = CreateObject("WScript.Shell")\n'
        'Set fs = CreateObject("Scripting.FileSystemObject")\n'
        'If Not fs.FileExists("native-shell-start.txt") Then\n'
        '    Set timing = fs.OpenTextFile("native-shell-start.txt", 2, True)\n'
        '    timing.WriteLine Replace(CStr(Timer * 1000), ",", ".")\n'
        '    timing.Close\n'
        'End If\n'
        'shell.Run Chr(34) & WScript.Arguments(0) & Chr(34), 1, False\n',
        encoding="ascii",
    )
    fixture.run_ps(r"""
        $recipe = Get-Content -LiteralPath .\native-shortcut.json -Raw | ConvertFrom-Json
        $shell = New-Object -ComObject WScript.Shell
        $link = $shell.CreateShortcut((Join-Path $PWD.Path 'd8sleep-native.lnk'))
        $link.TargetPath = $recipe.target
        $link.Arguments = $recipe.args
        $link.WorkingDirectory = $PWD.Path
        $link.Save()
    """)


def browser_target(fixture, count=1):
    def target():
        try:
            targets = fixture.browser_targets()
        except (FileNotFoundError, PermissionError, json.JSONDecodeError):
            # The PowerShell fixture may still be appending the dispatch record.
            return None
        return targets[-1][0] if len(targets) >= count else None
    return wait_for(target)


def title(window):
    text = ct.create_unicode_buffer(96)
    window_text(window, text, len(text))
    return text.value


def cold_browser_cases(desktop, playwright, executable, chromium, screenshots):
    timings = []
    with manifest_server() as occupied:
        for index in range(5):
            fixture = fixture_for(occupied)
            try:
                # Build the link on each cold run. The configured port is owned by a
                # separate fixture, so its default-browser URL must be replaced.
                make_link(fixture, executable)
                pause = fixture.project / "pause-startup"
                pause.touch()
                start = desktop.click(fixture)
                window, painted = wait_for(desktop.painted, timeout=5)
                marker = float((fixture.project / "native-shell-start.txt").read_text().strip())
                now = datetime.now()
                day_ms = ((now.hour * 60 + now.minute) * 60 + now.second) * 1000 + now.microsecond / 1000
                since_link = (day_ms - marker) % 86_400_000
                wall_origin = now.timestamp() * 1000 - since_link
                link_tick = ticks() - since_link
                timings.append(round(painted - link_tick))
                print(f"native paint run {index + 1}: {timings[-1]} ms from shell dispatch, "
                      f"{painted - start} ms including the isolated test driver startup", flush=True)
                if index == 0:
                    desktop.capture(window, screenshots / "native-loading.png" if screenshots else None)
                    for _ in range(4):
                        desktop.click(fixture)
                    assert desktop.windows() == [window]
                url = browser_target(fixture)
                state = state_of(fixture)
                assert state["port"] != occupied
                assert url == f'http://127.0.0.1:{state["port"]}/'
                with playwright.chromium.launch(headless=True, executable_path=chromium) as browser:
                    context = browser.new_context()
                    page = context.new_page()
                    if index == 0:
                        page.add_init_script("""
                            window.fixtureVisibility = sessionStorage.getItem('fixtureVisibility') || 'hidden';
                            Object.defineProperty(document, 'visibilityState', {
                                get() { return window.fixtureVisibility; },
                            });
                        """)
                    page.goto(url)
                    expect(page.get_by_role("heading", name="Starting d8sleep\u2026")).to_be_visible()
                    cdp = context.new_cdp_session(page)

                    def browser_paint():
                        result = cdp.send("Runtime.evaluate", {
                            "expression": "performance.timeOrigin + performance.getEntriesByName('first-contentful-paint')[0]?.startTime",
                            "returnByValue": True,
                        })["result"].get("value")
                        return round(result - wall_origin) if result else None

                    browser_visible = wait_for(browser_paint, timeout=5)
                    if index == 0:
                        page.wait_for_timeout(1100)
                        assert desktop.windows() == [window], "Hidden page dismissed the native splash"
                        page.evaluate("""() => {
                            window.fixtureVisibility = 'visible';
                            sessionStorage.setItem('fixtureVisibility', 'visible');
                            document.dispatchEvent(new Event('visibilitychange'));
                        }""")
                    wait_for(lambda: not desktop.windows())
                    pause.unlink()
                    expect(page.locator("#control")).to_be_visible(timeout=15000)
                    ready_ms = wait_for(browser_paint, timeout=5)
                    print(f"cold {index + 1}: native first paint {timings[-1]} ms; "
                          f"browser first paint {browser_visible} ms; dashboard first paint {ready_ms} ms", flush=True)
                    assert len(fixture.browser_targets()) == 1
                    if index == 0:
                        # Warm reuse must produce a fresh acknowledgment from the existing page.
                        reopened = desktop.click(fixture)
                        warm_window, _ = wait_for(desktop.painted, timeout=5)
                        assert warm_window and desktop.windows() == [warm_window]
                        wait_for(lambda: not desktop.windows())
                        assert state_of(fixture) == state and len(fixture.browser_targets()) == 1
                        print(f"warm reuse closed the splash in {ticks() - reopened} ms with one page and server",
                              flush=True)
                    context.close()
                fixture.assert_desktop_exits(state)
            finally:
                for window in desktop.windows():
                    post_message(window, 0x0010, 0, 0)
                assert fixture.doCleanups()
    print(f"Native paint median={sorted(timings)[2]} ms max={max(timings)} ms", flush=True)
    assert max(timings) < 1000


def profile_and_reopen(desktop, playwright, executable, chromium):
    with socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        port = listener.getsockname()[1]
    fixture = fixture_for(port)
    try:
        path, arguments = fixture.app_arguments("127.0.0.1", port)
        with playwright.chromium.launch(headless=True, executable_path=chromium) as browser:
            context = browser.new_context()
            for number, fields in enumerate(((encoded(str(path)), encoded(arguments)),
                                             ("invalid!", encoded(arguments)), ("only-one",)), start=1):
                make_link(fixture, executable, fields)
                desktop.click(fixture)
                wait_for(desktop.painted, timeout=5)
                browser_target(fixture, number)
                state = state_of(fixture)
                url = f'http://127.0.0.1:{state["port"]}/'
                assert fixture.browser_targets()[-1] == ([str(path), arguments] if number == 1 else [url, ""])
                assert state["port"] == port
                page = context.new_page()
                page.goto(url)
                expect(page.locator("#control")).to_be_visible(timeout=15000)
                wait_for(lambda: not desktop.windows())
                assert len(context.pages) == 1
                page.close()
            context.close()
        fixture.assert_desktop_exits(state)
        print("retained profile without a historical link; close/reopen and safe malformed/partial fallback passed", flush=True)
    finally:
        for window in desktop.windows():
            post_message(window, 0x0010, 0, 0)
        assert fixture.doCleanups()


def failure_case(desktop, executable, screenshots):
    with socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        port = listener.getsockname()[1]
    fixture = fixture_for(port)
    try:
        make_link(fixture, executable, ("invalid",))
        # The controller cannot form a listener with an invalid configured port.
        fixture.env["PORT"] = "invalid"
        before = desktop.click(fixture)
        window, first = wait_for(desktop.painted, timeout=5)
        wait_for(lambda: title(window) == "Couldn't start d8sleep")
        assert not fixture.desktop_state.exists()
        assert not (fixture.project / "browser.jsonl").exists()
        desktop.capture(window, screenshots / "native-failure.png" if screenshots else None)
        assert post_message(window, 0x0010, 0, 0)
        wait_for(lambda: not desktop.windows())
        print(f"sanitized failure without a listener or browser, native paint {first - before} ms", flush=True)
    finally:
        assert fixture.doCleanups()


def missing_display_case(desktop, executable):
    with socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        port = listener.getsockname()[1]
    fixture = fixture_for(port)
    try:
        make_link(fixture, executable)
        desktop.click(fixture)
        window, _ = wait_for(desktop.painted, timeout=5)
        browser_target(fixture)
        state = state_of(fixture)
        # Shell dispatch alone must never dismiss the splash.
        assert desktop.windows() == [window]
        wait_for(lambda: title(window) == "Couldn't start d8sleep", timeout=35)
        assert desktop.windows() == [window]
        assert post_message(window, 0x0010, 0, 0)
        wait_for(lambda: not desktop.windows())
        fixture.assert_desktop_exits(state)
        print("missing display acknowledgment timed out without auto-closing the splash", flush=True)
    finally:
        assert fixture.doCleanups()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--exe", type=Path, required=True)
    parser.add_argument("--chromium", required=True)
    parser.add_argument("--screenshots", type=Path)
    args = parser.parse_args()
    if args.screenshots:
        args.screenshots.mkdir(parents=True, exist_ok=True)
    desktop = PrivateDesktop()
    try:
        with sync_playwright() as playwright:
            cold_browser_cases(desktop, playwright, args.exe.resolve(), args.chromium, args.screenshots)
            profile_and_reopen(desktop, playwright, args.exe.resolve(), args.chromium)
        failure_case(desktop, args.exe.resolve(), args.screenshots)
        missing_display_case(desktop, args.exe.resolve())
    finally:
        desktop.close()


if __name__ == "__main__":
    main()
