// Stand-in for nexapos_mobile.exe in the installer update test
// (.github/workflows/installer-test.yml). FAKE_VERSION 1 plays a NexaPOS from
// before the fix, 2 checks the update signal exactly as windows/runner/main.cpp.
#include <windows.h>

#include <string>

#ifdef FAKE_CHECKS_UPDATE_GUARD
#include "update_guard.h"
#endif

extern "C" __declspec(dllimport) int FakePluginVersion();

// One line per start in %FAKE_NEXAPOS_LOG%, for the test's report.
static void Note(const char* what, int plugin_version) {
  wchar_t path[MAX_PATH];
  if (!::GetEnvironmentVariableW(L"FAKE_NEXAPOS_LOG", path, MAX_PATH)) return;
  HANDLE log = ::CreateFileW(path, FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE,
                             nullptr, OPEN_ALWAYS, 0, nullptr);
  if (log == INVALID_HANDLE_VALUE) return;
  char line[160];
  const int length = ::wsprintfA(line, "%lu %s program-v%d plugin-v%d\r\n",
                                 ::GetTickCount(), what, FAKE_VERSION, plugin_version);
  DWORD written = 0;
  ::WriteFile(log, line, length, &written, nullptr);
  ::CloseHandle(log);
}

int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR, int) {
#ifdef FAKE_CHECKS_UPDATE_GUARD
  if (UpdateInProgress(kUpdateInProgressName)) {
    Note("quit-during-update", 0);
    return 0;
  }
#endif
  wchar_t program[MAX_PATH];
  ::GetModuleFileNameW(nullptr, program, MAX_PATH);
  std::wstring folder(program);
  folder.resize(folder.find_last_of(L'\\'));
  // Like the Dart VM with data\app.so, at its most stubborn: open without
  // write or delete sharing and map it, so it can be neither replaced nor renamed.
  HANDLE code = ::CreateFileW((folder + L"\\data\\app.so").c_str(), GENERIC_READ,
                              FILE_SHARE_READ, nullptr, OPEN_EXISTING, 0, nullptr);
  HANDLE mapping = code != INVALID_HANDLE_VALUE
                       ? ::CreateFileMappingW(code, nullptr, PAGE_READONLY, 0, 0, nullptr)
                       : nullptr;
  const void* view = mapping ? ::MapViewOfFile(mapping, FILE_MAP_READ, 0, 0, 0) : nullptr;
  Note(view ? "running" : "running-without-app.so", FakePluginVersion());
  ::Sleep(120000);
  return 0;
}
