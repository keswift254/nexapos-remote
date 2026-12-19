#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "single_instance.h"
#include "update_guard.h"
#include "utils.h"

namespace {

// Brings the running NexaPOS window to the front. False when there is none
// (yet).
bool ShowExistingWindow() {
  HWND existing = ::FindWindow(L"FLUTTER_RUNNER_WIN32_WINDOW", L"NexaPOS");
  if (!existing) return false;
  DWORD process_id = 0;
  ::GetWindowThreadProcessId(existing, &process_id);
  ::AllowSetForegroundWindow(process_id);
  if (::IsIconic(existing)) ::ShowWindow(existing, SW_RESTORE);
  ::SetForegroundWindow(existing);
  return true;
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Setup is replacing the program files: quit before touching anything; Setup
  // opens NexaPOS itself when it is done (see update_guard.h).
  if (UpdateInProgress(kUpdateInProgressName)) return EXIT_SUCCESS;

  // A browser return activates the waiting app, without opening its database twice.
  const auto arguments = GetCommandLineArguments();
  if (arguments.size() == 1 &&
      (arguments[0] == "nexapos://checkout-return" ||
       arguments[0] == "nexapos://checkout-return/")) {
    if (ShowExistingWindow()) return EXIT_SUCCESS;
  }

  // NexaPOS already running: show it instead of starting a second copy (see
  // single_instance.h).
  bool already_running = false;
  HANDLE single_instance =
      TakeSingleInstanceLock(kSingleInstanceName, &already_running);
  if (already_running) {
    ShowExistingWindow();
    return EXIT_SUCCESS;
  }
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  // Both editions draw with Flutter's older renderer (Skia), not Impeller.
  //
  // Windows 7/8 edition (since 1.0.40): Impeller refuses to run without a GPU
  // surface ("Impeller backend does not support software rendering"). The
  // patched engine below Windows 10 deliberately draws in software, so on those
  // systems the older renderer must be used or the app never opens.
  //
  // Windows 10/11 edition (since 2.1.15): owner, 2026-12-19: "on windows ...
  // the app now is super laggy". Measured on the shop's PC (Intel HD Graphics,
  // 1920x1080, Flutter 3.47.1) scrolling a long list: Impeller took 181 ms a
  // frame (5 frames a second) where Skia took 17 ms (48 frames a second) - the
  // same screen, ten times faster. Skia was Flutter's renderer on Windows for
  // years and is what the Windows 7/8 edition has always used.
  project.set_impeller_switch(flutter::ImpellerSwitch::Disabled);

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"NexaPOS", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  if (single_instance != nullptr) ::CloseHandle(single_instance);
  return EXIT_SUCCESS;
}
