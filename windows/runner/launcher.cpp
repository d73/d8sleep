#include <windows.h>
#include <string>

// Identify the installation directory even if reached via a junction.
// Hold the mutex for the process lifetime, including during Flutter shutdown.
static HANDLE LockInstallation(const std::wstring& folder) {
  HANDLE dir = CreateFileW(folder.c_str(), FILE_READ_ATTRIBUTES,
      FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
      OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, nullptr);
  if (dir == INVALID_HANDLE_VALUE) return nullptr;
  BY_HANDLE_FILE_INFORMATION info{};
  const BOOL ok = GetFileInformationByHandle(dir, &info);
  CloseHandle(dir);
  if (!ok) return nullptr;
  const std::wstring name = L"Global\\d8sleep-" +
      std::to_wstring(info.dwVolumeSerialNumber) + L"-" +
      std::to_wstring(info.nFileIndexHigh) + L"-" +
      std::to_wstring(info.nFileIndexLow);
  HANDLE lock = CreateMutexW(nullptr, FALSE, name.c_str());
  if (lock && GetLastError() == ERROR_ALREADY_EXISTS) {
    CloseHandle(lock);
    SetLastError(ERROR_ALREADY_EXISTS);
    return nullptr;
  }
  return lock;
}

// This tiny static-CRT entry point has no dependency on the Flutter DLLs.
int APIENTRY wWinMain(HINSTANCE, HINSTANCE, wchar_t*, int) {
  std::wstring path(32768, L'\0');
  const DWORD count = GetModuleFileNameW(nullptr, path.data(), static_cast<DWORD>(path.size()));
  if (!count || count >= path.size()) return EXIT_FAILURE;
  path.resize(count);
  path.resize(path.find_last_of(L'\\') + 1);
  if (!LockInstallation(path)) {
    const bool running = GetLastError() == ERROR_ALREADY_EXISTS;
    MessageBoxW(nullptr, running ? L"d8sleep is already running from this folder."
                                : L"Could not lock this d8sleep installation.",
                L"d8sleep", running ? MB_ICONINFORMATION : MB_ICONERROR);
    return running ? EXIT_SUCCESS : EXIT_FAILURE;
  }
  path += L"runtime";
  if (!SetDefaultDllDirectories(LOAD_LIBRARY_SEARCH_SYSTEM32 | LOAD_LIBRARY_SEARCH_USER_DIRS) ||
      !AddDllDirectory(path.c_str())) return EXIT_FAILURE;
  const auto module = LoadLibraryExW((path + L"\\d8sleep_core.dll").c_str(), nullptr,
      LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_DEFAULT_DIRS);
  using Entry = int (*)();
  const auto entry = module ? GetProcAddress(module, "RunD8Sleep") : nullptr;
  if (!entry) {
    MessageBoxW(nullptr, L"Keep d8sleep.exe and the runtime folder together.",
                L"d8sleep", MB_ICONERROR);
    return EXIT_FAILURE;
  }
  Entry run = nullptr;
  static_assert(sizeof(run) == sizeof(entry));
  memcpy(&run, &entry, sizeof(run));
  return run();
}
