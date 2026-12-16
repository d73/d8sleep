#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <shellapi.h>
#include <sddl.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <string>
#include <string_view>
#include <vector>

namespace {
constexpr wchar_t kWindowClass[] = L"d8sleepNativeSplash";
constexpr wchar_t kTitle[] = L"Starting d8sleep";
constexpr char kDisplayed[] = "D8SLEEP_DISPLAYED\r\n";
constexpr UINT kStartController = WM_APP + 1;
constexpr UINT_PTR kPoll = 1;
constexpr ULONGLONG kSplashTimeout = 38000;
constexpr int kWidth = 360;
constexpr int kHeight = 260;
constexpr COLORREF kPanel = RGB(27, 32, 43);
constexpr COLORREF kBorder = RGB(48, 54, 69);
constexpr COLORREF kText = RGB(238, 238, 241);
constexpr COLORREF kSecondary = RGB(169, 176, 189);
constexpr COLORREF kBlue = RGB(91, 159, 238);
constexpr COLORREF kRose = RGB(229, 180, 170);

class Handle {
public:
    explicit Handle(HANDLE handle = nullptr) : value_(handle) {}
    ~Handle() { reset(); }
    Handle(const Handle&) = delete;
    Handle& operator=(const Handle&) = delete;
    HANDLE get() const { return value_; }
    HANDLE release() { HANDLE handle = value_; value_ = nullptr; return handle; }
    explicit operator bool() const { return value_ && value_ != INVALID_HANDLE_VALUE; }
    void reset(HANDLE handle = nullptr) {
        if (*this) CloseHandle(value_);
        value_ = handle;
    }
private:
    HANDLE value_;
};

struct Splash {
    Handle controller;
    Handle output;
    std::wstring browser;
    std::wstring arguments;
    std::string acknowledgment;
    HWND closeButton = nullptr;
    ULONGLONG started = GetTickCount64();
    UINT dpi = USER_DEFAULT_SCREEN_DPI;
    BOOL animations = TRUE;
    bool failed = false;
    bool timedOut = false;
    bool painted = false;
};

int px(const Splash& splash, int value) {
    return MulDiv(value, static_cast<int>(splash.dpi), USER_DEFAULT_SCREEN_DPI);
}

std::wstring executableDirectory() {
    std::wstring path(32768, L'\0');
    DWORD length = GetModuleFileNameW(nullptr, path.data(), static_cast<DWORD>(path.size()));
    if (!length || length >= path.size()) return {};
    path.resize(length);
    path.resize(path.find_last_of(L'\\'));
    return path;
}

bool base64Field(std::wstring_view value) {
    if (value.empty() || value.size() > 8192 || value.size() % 4 != 0) return false;
    const auto end = value.find(L'=');
    if (end != value.npos && (value.size() - end > 2 || value.find_first_not_of(L'=', end) != value.npos))
        return false;
    for (wchar_t ch : value.substr(0, end)) {
        if (!((ch >= L'A' && ch <= L'Z') || (ch >= L'a' && ch <= L'z') ||
              (ch >= L'0' && ch <= L'9') || ch == L'+' || ch == L'/')) return false;
    }
    return true;
}

void readBrowserSelection(Splash& splash) {
    int count = 0;
    auto args = CommandLineToArgvW(GetCommandLineW(), &count);
    if (!args) return;
    // Only the two existing opaque fields move to the verified controller.
    // Partial or malformed fields use the controller's normal discovery.
    if (count == 3 && base64Field(args[1]) && base64Field(args[2])) {
        splash.browser = args[1];
        splash.arguments = args[2];
    }
    LocalFree(args);
}

bool acquireLock(Handle& lock, const std::wstring& directory) {
    Handle token;
    HANDLE rawToken = nullptr;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &rawToken)) return false;
    token.reset(rawToken);
    DWORD size = 0;
    GetTokenInformation(token.get(), TokenUser, nullptr, 0, &size);
    if (!size) return false;
    std::vector<unsigned char> bytes(size);
    if (!GetTokenInformation(token.get(), TokenUser, bytes.data(), size, &size)) return false;
    const auto* user = reinterpret_cast<const TOKEN_USER*>(bytes.data());
    LPWSTR rawSid = nullptr;
    if (!ConvertSidToStringSidW(user->User.Sid, &rawSid)) return false;
    std::wstring sid(rawSid);
    LocalFree(rawSid);

    std::wstring key = directory;
    CharLowerBuffW(key.data(), static_cast<DWORD>(key.size()));
    std::uint64_t hash = 14695981039346656037ull;
    for (wchar_t ch : key) hash = (hash ^ static_cast<std::uint16_t>(ch)) * 1099511628211ull;
    const std::wstring name = L"Local\\d8sleep-splash-" + sid + L"-" + std::to_wstring(hash);
    const std::wstring acl = L"D:P(A;;GA;;;SY)(A;;GA;;;" + sid + L")";
    PSECURITY_DESCRIPTOR descriptor = nullptr;
    if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(acl.c_str(), SDDL_REVISION_1,
                                                               &descriptor, nullptr)) return false;
    SECURITY_ATTRIBUTES security{sizeof(security), descriptor, FALSE};
    HANDLE rawLock = CreateMutexW(&security, FALSE, name.c_str());
    const bool existing = GetLastError() == ERROR_ALREADY_EXISTS;
    LocalFree(descriptor);
    lock.reset(rawLock);
    return lock && !existing;
}

std::vector<wchar_t> childEnvironment(HANDLE writer) {
    constexpr wchar_t pipeVariable[] = L"D8SLEEP_DISPLAY_PIPE=";
    const auto block = GetEnvironmentStringsW();
    if (!block) return {};
    std::vector<std::wstring> entries;
    for (auto entry = block; *entry; entry += wcslen(entry) + 1) {
        const auto length = wcslen(entry);
        if (length >= 6 && CompareStringOrdinal(entry, 6, L"EIGHT_", 6, TRUE) == CSTR_EQUAL) continue;
        constexpr int prefix = ARRAYSIZE(pipeVariable) - 1;
        if (length >= prefix && CompareStringOrdinal(entry, prefix, pipeVariable, prefix, TRUE) == CSTR_EQUAL)
            continue;
        entries.emplace_back(entry);
    }
    FreeEnvironmentStringsW(block);
    entries.emplace_back(std::wstring(pipeVariable) + std::to_wstring(reinterpret_cast<UINT_PTR>(writer)));
    std::sort(entries.begin(), entries.end(), [](const std::wstring& left, const std::wstring& right) {
        return CompareStringOrdinal(left.c_str(), -1, right.c_str(), -1, TRUE) == CSTR_LESS_THAN;
    });
    std::vector<wchar_t> result;
    for (const auto& entry : entries) {
        result.insert(result.end(), entry.begin(), entry.end());
        result.push_back(L'\0');
    }
    result.push_back(L'\0');
    return result;
}

bool startController(Splash& splash) {
    const auto bin = executableDirectory();
    const auto separator = bin.find_last_of(L'\\');
    if (separator == std::wstring::npos) return false;
    const auto directory = bin.substr(0, separator) + L"\\scripts";
    wchar_t system[MAX_PATH]{};
    const auto length = GetSystemDirectoryW(system, ARRAYSIZE(system));
    if (!length || length >= ARRAYSIZE(system)) return false;
    const std::wstring shell = std::wstring(system) + L"\\WindowsPowerShell\\v1.0\\powershell.exe";
    std::wstring command = L"\"" + shell + L"\" -NoProfile -NonInteractive -WindowStyle Hidden"
        L" -ExecutionPolicy Bypass -File \"" + directory + L"\\app-control.ps1\" launch -FromShortcut -AwaitDisplay";
    if (!splash.browser.empty()) {
        command += L" -BrowserPathBase64 " + splash.browser + L" -BrowserArgumentsBase64 " + splash.arguments;
    }

    SECURITY_ATTRIBUTES inherit{sizeof(inherit), nullptr, TRUE};
    HANDLE readEnd = nullptr, writeEnd = nullptr;
    if (!CreatePipe(&readEnd, &writeEnd, &inherit, 0)) return false;
    Handle reader(readEnd), writer(writeEnd);
    if (!SetHandleInformation(reader.get(), HANDLE_FLAG_INHERIT, 0)) return false;
    Handle input(CreateFileW(L"NUL", GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE,
                            &inherit, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr));
    Handle errors(CreateFileW(L"NUL", GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE,
                             &inherit, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr));
    if (!input || !errors) return false;
    auto environment = childEnvironment(writer.get());
    if (environment.empty()) return false;

    SIZE_T size = 0;
    InitializeProcThreadAttributeList(nullptr, 1, 0, &size);
    if (!size) return false;
    std::vector<unsigned char> storage(size);
    auto attributes = reinterpret_cast<LPPROC_THREAD_ATTRIBUTE_LIST>(storage.data());
    if (!InitializeProcThreadAttributeList(attributes, 1, 0, &size)) return false;
    HANDLE handles[] = {input.get(), writer.get(), errors.get()};
    PROCESS_INFORMATION child{};
    BOOL created = FALSE;
    if (UpdateProcThreadAttribute(attributes, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST, handles,
                                  sizeof(handles), nullptr, nullptr)) {
        STARTUPINFOEXW info{};
        info.StartupInfo.cb = sizeof(info);
        info.StartupInfo.dwFlags = STARTF_USESTDHANDLES | STARTF_USESHOWWINDOW;
        info.StartupInfo.wShowWindow = SW_HIDE;
        info.StartupInfo.hStdInput = input.get();
        info.StartupInfo.hStdOutput = errors.get();
        info.StartupInfo.hStdError = errors.get();
        info.lpAttributeList = attributes;
        created = CreateProcessW(shell.c_str(), command.data(), nullptr, nullptr, TRUE,
                                  CREATE_NO_WINDOW | CREATE_UNICODE_ENVIRONMENT | EXTENDED_STARTUPINFO_PRESENT,
                                  environment.data(), directory.c_str(), &info.StartupInfo, &child);
    }
    DeleteProcThreadAttributeList(attributes);
    if (!created) return false;
    CloseHandle(child.hThread);
    splash.controller.reset(child.hProcess);
    splash.output.reset(reader.release());
    return true;
}

void fill(HDC dc, RECT box, COLORREF color) {
    HBRUSH brush = CreateSolidBrush(color);
    FillRect(dc, &box, brush);
    DeleteObject(brush);
}

void label(HDC dc, const Splash& splash, const wchar_t* text, int top, int height,
           int points, int weight, COLORREF color) {
    HFONT font = CreateFontW(-px(splash, points), 0, 0, 0, weight, FALSE, FALSE, FALSE,
                             DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS,
                             CLEARTYPE_QUALITY, DEFAULT_PITCH, L"Segoe UI");
    const auto previous = SelectObject(dc, font);
    SetBkMode(dc, TRANSPARENT);
    SetTextColor(dc, color);
    RECT box{px(splash, 12), px(splash, top), px(splash, kWidth - 12), px(splash, top + height)};
    DrawTextW(dc, text, -1, &box, DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX);
    SelectObject(dc, previous);
    DeleteObject(font);
}

void paintSplash(HWND window, HDC dc, const Splash& splash) {
    RECT bounds{};
    GetClientRect(window, &bounds);
    fill(dc, bounds, kBorder);
    InflateRect(&bounds, -px(splash, 1), -px(splash, 1));
    fill(dc, bounds, kPanel);
    const ULONGLONG elapsed = GetTickCount64() - splash.started;
    const auto accent = splash.failed ? kRose : kBlue;
    const int cx = px(splash, kWidth / 2), cy = px(splash, 65), r = px(splash, 33);
    auto hollow = SelectObject(dc, GetStockObject(NULL_BRUSH));
    HPEN track = CreatePen(PS_SOLID, px(splash, 3), splash.failed ? kRose : RGB(45, 68, 95));
    auto savedPen = SelectObject(dc, track);
    Ellipse(dc, cx-r, cy-r, cx+r, cy+r);
    HPEN pen = CreatePen(PS_SOLID, px(splash, 3), accent);
    SelectObject(dc, pen);
    if (splash.failed) {
        POINT triangle[] = {{cx, cy-px(splash, 10)}, {cx-px(splash, 12), cy+px(splash, 10)},
                            {cx+px(splash, 12), cy+px(splash, 10)}};
        Polygon(dc, triangle, ARRAYSIZE(triangle));
        MoveToEx(dc, cx, cy-px(splash, 4), nullptr);
        LineTo(dc, cx, cy+px(splash, 3));
        SetPixelV(dc, cx, cy+px(splash, 6), accent);
    } else {
        const double angle = (splash.animations ? static_cast<double>(elapsed % 1400) / 1400.0 : .15) * 6.28318531;
        auto x = [&](double a) { return cx + static_cast<int>(r * std::cos(a)); };
        auto y = [&](double a) { return cy + static_cast<int>(r * std::sin(a)); };
        Arc(dc, cx-r, cy-r, cx+r, cy+r, x(angle), y(angle), x(angle-1.6), y(angle-1.6));
        auto noPen = SelectObject(dc, GetStockObject(NULL_PEN));
        auto moon = CreateSolidBrush(kText);
        SelectObject(dc, moon);
        const int size = px(splash, 12);
        Ellipse(dc, cx-size, cy-size, cx+size, cy+size);
        auto cutout = CreateSolidBrush(kPanel);
        SelectObject(dc, cutout);
        Ellipse(dc, cx-px(splash, 5), cy-px(splash, 16), cx+px(splash, 19), cy+px(splash, 8));
        SelectObject(dc, hollow);
        SelectObject(dc, noPen);
        DeleteObject(cutout);
        DeleteObject(moon);
    }
    SelectObject(dc, savedPen);
    SelectObject(dc, hollow);
    DeleteObject(pen);
    DeleteObject(track);

    if (splash.failed) {
        label(dc, splash, L"Couldn't start d8sleep", 108, 27, 21, FW_SEMIBOLD, kText);
        label(dc, splash, splash.timedOut ? L"The dashboard didn't appear in time."
                                          : L"The local server could not finish starting.",
              144, 26, 15, FW_NORMAL, kRose);
        return;
    }
    label(dc, splash, L"Starting d8sleep\u2026", 108, 27, 21, FW_SEMIBOLD, kText);
    label(dc, splash, elapsed >= 4000 ? L"Still starting\u2026" : L"Waiting for local server",
          143, 24, 15, FW_NORMAL, kSecondary);
    fill(dc, {px(splash, 36), px(splash, 184), px(splash, 324), px(splash, 190)}, kBorder);
    const int start = splash.animations ? 36 + static_cast<int>(elapsed % 1800) * 175 / 1800 : 125;
    fill(dc, {px(splash, start), px(splash, 184), px(splash, start+112), px(splash, 190)}, accent);
    label(dc, splash, L"This window will open automatically when ready.", 204, 28, 13, FW_NORMAL, kSecondary);
}

void showFailure(HWND window, Splash& splash, bool timeout = false) {
    splash.failed = true;
    splash.timedOut = timeout;
    KillTimer(window, kPoll);
    splash.output.reset();
    splash.controller.reset();
    SetWindowTextW(window, L"Couldn't start d8sleep");
    splash.closeButton = CreateWindowW(L"BUTTON", L"Close", WS_VISIBLE | WS_CHILD | WS_TABSTOP | BS_OWNERDRAW,
                                       px(splash, 128), px(splash, 200), px(splash, 104), px(splash, 32),
                                       window, reinterpret_cast<HMENU>(IDCANCEL), GetModuleHandleW(nullptr), nullptr);
    if (splash.closeButton) SetFocus(splash.closeButton);
    InvalidateRect(window, nullptr, FALSE);
}

void poll(HWND window, Splash& splash) {
    if (GetTickCount64() - splash.started >= kSplashTimeout) {
        showFailure(window, splash, true);
        return;
    }
    if (splash.output) {
        DWORD code = STILL_ACTIVE;
        const bool exited = GetExitCodeProcess(splash.controller.get(), &code) && code != STILL_ACTIVE;
        for (;;) {
            DWORD available = 0;
            if (!PeekNamedPipe(splash.output.get(), nullptr, 0, nullptr, &available, nullptr)) {
                const DWORD error = GetLastError();
                const bool eof = error == ERROR_BROKEN_PIPE || error == ERROR_PIPE_NOT_CONNECTED;
                if (!eof || splash.acknowledgment != kDisplayed || (exited && code != 0))
                    showFailure(window, splash, exited && code == 2);
                else if (exited)
                    DestroyWindow(window);
                return;
            }
            if (!available) break;
            char buffer[64];
            DWORD read = 0;
            if (!ReadFile(splash.output.get(), buffer, (std::min)(available, static_cast<DWORD>(sizeof(buffer))),
                          &read, nullptr) || !read) {
                showFailure(window, splash);
                return;
            }
            splash.acknowledgment.append(buffer, read);
            if (std::string_view(kDisplayed).substr(0, splash.acknowledgment.size()) != splash.acknowledgment) {
                showFailure(window, splash);
                return;
            }
        }
        if (exited && code != 0) {
            showFailure(window, splash, code == 2);
            return;
        }
    }
    InvalidateRect(window, nullptr, FALSE);
}

LRESULT CALLBACK windowProc(HWND window, UINT message, WPARAM wParam, LPARAM lParam) {
    if (message == WM_NCCREATE) {
        auto create = reinterpret_cast<CREATESTRUCTW*>(lParam);
        SetWindowLongPtrW(window, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(create->lpCreateParams));
    }
    auto splash = reinterpret_cast<Splash*>(GetWindowLongPtrW(window, GWLP_USERDATA));
    switch (message) {
    case WM_PAINT:
        if (splash) {
            PAINTSTRUCT ps{};
            HDC dc = BeginPaint(window, &ps);
            paintSplash(window, dc, *splash);
            EndPaint(window, &ps);
            if (!splash->painted) {
                splash->painted = true;
                SetPropW(window, L"d8sleepFirstPaint", reinterpret_cast<HANDLE>(GetTickCount64()));
            }
            return 0;
        }
        break;
    case WM_PRINT:
    case WM_PRINTCLIENT:
        if (splash) {
            HDC dc = reinterpret_cast<HDC>(wParam);
            paintSplash(window, dc, *splash);
            if (splash->closeButton) {
                const int saved = SaveDC(dc);
                SetViewportOrgEx(dc, px(*splash, 128), px(*splash, 200), nullptr);
                SendMessageW(splash->closeButton, WM_PRINT, wParam, PRF_CLIENT | PRF_ERASEBKGND);
                RestoreDC(dc, saved);
            }
            return 0;
        }
        break;
    case WM_DRAWITEM:
        if (splash && wParam == IDCANCEL) {
            const auto& item = *reinterpret_cast<const DRAWITEMSTRUCT*>(lParam);
            RECT box = item.rcItem;
            fill(item.hDC, box, (item.itemState & ODS_SELECTED) ? RGB(75, 65, 102) : RGB(103, 89, 135));
            SetTextColor(item.hDC, kText);
            SetBkMode(item.hDC, TRANSPARENT);
            DrawTextW(item.hDC, L"Close", -1, &box, DT_CENTER | DT_VCENTER | DT_SINGLELINE);
            if (item.itemState & ODS_FOCUS) {
                InflateRect(&box, -px(*splash, 2), -px(*splash, 2));
                DrawFocusRect(item.hDC, &box);
            }
            return TRUE;
        }
        break;
    case WM_DPICHANGED:
        if (splash) {
            splash->dpi = HIWORD(wParam);
            const auto placement = reinterpret_cast<const RECT*>(lParam);
            SetWindowPos(window, nullptr, placement->left, placement->top,
                         px(*splash, kWidth), px(*splash, kHeight), SWP_NOZORDER | SWP_NOACTIVATE);
            return 0;
        }
        break;
    case WM_SIZE:
        if (splash && LOWORD(lParam) && HIWORD(lParam)) {
            auto region = CreateRoundRectRgn(0, 0, LOWORD(lParam)+1, HIWORD(lParam)+1,
                                             px(*splash, 26), px(*splash, 26));
            if (region && !SetWindowRgn(window, region, TRUE)) DeleteObject(region);
            if (splash->closeButton)
                MoveWindow(splash->closeButton, px(*splash, 128), px(*splash, 200),
                           px(*splash, 104), px(*splash, 32), TRUE);
        }
        return 0;
    case kStartController:
        if (splash && splash->painted) {
            if (startController(*splash)) SetTimer(window, kPoll, 50, nullptr);
            else showFailure(window, *splash);
        }
        return 0;
    case WM_TIMER:
        if (splash && wParam == kPoll) poll(window, *splash);
        return 0;
    case WM_KEYDOWN:
        if (wParam == VK_ESCAPE) {
            DestroyWindow(window);
            return 0;
        }
        break;
    case WM_COMMAND:
        if (LOWORD(wParam) == IDCANCEL) {
            DestroyWindow(window);
            return 0;
        }
        break;
    case WM_DESTROY:
        RemovePropW(window, L"d8sleepFirstPaint");
        PostQuitMessage(0);
        return 0;
    }
    return DefWindowProcW(window, message, wParam, lParam);
}
}

int WINAPI wWinMain(HINSTANCE instance, HINSTANCE, PWSTR, int) {
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    const auto directory = executableDirectory();
    Handle lock;
    if (directory.empty() || !acquireLock(lock, directory)) return 0;
    Splash splash;
    readBrowserSelection(splash);
    SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, &splash.animations, 0);
    POINT cursor{};
    GetCursorPos(&cursor);
    const auto previous = GetForegroundWindow();
    const auto monitor = previous ? MonitorFromWindow(previous, MONITOR_DEFAULTTONEAREST)
                                  : MonitorFromPoint(cursor, MONITOR_DEFAULTTOPRIMARY);
    MONITORINFO screen{};
    screen.cbSize = sizeof(screen);
    if (!GetMonitorInfoW(monitor, &screen)) return 1;
    WNDCLASSW type{};
    type.lpfnWndProc = windowProc;
    type.hInstance = instance;
    type.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    type.lpszClassName = kWindowClass;
    if (!RegisterClassW(&type)) return 1;
    const RECT area = screen.rcWork;
    HWND window = CreateWindowExW(WS_EX_APPWINDOW, kWindowClass, kTitle, WS_POPUP,
                                   (area.left+area.right)/2, (area.top+area.bottom)/2,
                                   kWidth, kHeight, nullptr, nullptr, instance, &splash);
    if (!window) return 1;
    splash.dpi = GetDpiForWindow(window);
    if (!splash.dpi) splash.dpi = USER_DEFAULT_SCREEN_DPI;
    const int width = px(splash, kWidth), height = px(splash, kHeight);
    SetWindowPos(window, nullptr, (area.left+area.right-width)/2, (area.top+area.bottom-height)/2,
                 width, height, SWP_NOZORDER);
    ShowWindow(window, SW_SHOWNORMAL);
    UpdateWindow(window);
    PostMessageW(window, kStartController, 0, 0);
    MSG message{};
    while (GetMessageW(&message, nullptr, 0, 0) > 0) {
        if (!IsDialogMessageW(window, &message)) {
            TranslateMessage(&message);
            DispatchMessageW(&message);
        }
    }
    return 0;
}
