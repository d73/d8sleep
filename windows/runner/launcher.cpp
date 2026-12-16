#include <windows.h>
#include <string>

// This tiny static-CRT entry point has no dependency on the Flutter DLLs.
int APIENTRY wWinMain(HINSTANCE, HINSTANCE, wchar_t*, int) {
  std::wstring path(32768, L'\0');
  const DWORD count = GetModuleFileNameW(nullptr, path.data(), static_cast<DWORD>(path.size()));
  if (!count || count >= path.size()) return EXIT_FAILURE;
  path.resize(count);
  path.resize(path.find_last_of(L'\\') + 1);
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
