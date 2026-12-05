#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"

#include <bitsdojo_window_windows/bitsdojo_window_plugin.h>
auto bdw = bitsdojo_window_configure(BDW_CUSTOM_FRAME | BDW_HIDE_ON_STARTUP);

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  HANDLE hMutex = nullptr;

#ifdef NDEBUG
  // ── Single-instance guard (Release builds only) ───────────────────────────
  // Prevents a second release instance from launching and fighting over Hive
  // lock files (which causes the PathAccessException / errno=32 startup crash).
  // If an instance is already running with an active window, bring it to front.
  //
  // The mutex is OWNED by the running copy (bInitialOwner TRUE / WaitForSingleObject) and
  // released at exit; Windows also releases it (WAIT_ABANDONED) if the copy dies. A second
  // copy never runs while another holds it: it brings the old window forward, or — when
  // the old copy is still closing / hung with no window — waits up to 15 s for it to let
  // go, then gives up with a message. (Before, a second copy ran whenever FindWindow found
  // nothing and opened Hive with the core boxes locked: Haji Camp PCs, 2026-12-04.)
  hMutex = ::CreateMutex(nullptr, TRUE, L"GmwfSingleInstanceMutex");
  if (hMutex == nullptr) {
    ::MessageBox(nullptr,
                 L"GMWF could not start its single-copy check. Please try again.",
                 L"GMWF", MB_OK | MB_ICONWARNING);
    ::CoUninitialize();
    return EXIT_FAILURE;
  }
  if (::GetLastError() == ERROR_ALREADY_EXISTS) {
    // We got a handle but not ownership. Another copy holds it.
    HWND existing = ::FindWindow(L"FLUTTER_RUNNER_WIN32_WINDOW", nullptr);
    if (!existing) {
      existing = ::FindWindow(nullptr, L"Gulzar Madina Dispensary");
    }
    if (!existing) {
      existing = ::FindWindow(nullptr, L"GMWF");
    }
    if (!existing) {
      existing = ::FindWindow(nullptr, L"Gulzar Madina Welfare Foundation");
    }
    if (existing && ::IsWindowVisible(existing)) {
      if (::IsIconic(existing)) {
        ::ShowWindow(existing, SW_RESTORE);
      } else {
        ::ShowWindow(existing, SW_SHOW);
      }
      // This copy was just started by the user, so it may hand the focus to the running one.
      DWORD existing_pid = 0;
      ::GetWindowThreadProcessId(existing, &existing_pid);
      if (existing_pid != 0) ::AllowSetForegroundWindow(existing_pid);
      ::BringWindowToTop(existing);
      ::SetForegroundWindow(existing);
      ::CloseHandle(hMutex);
      ::CoUninitialize();
      return 0;
    }
    // No visible window: the old copy is still shutting down (or hung). Wait for it.
    const DWORD wait = ::WaitForSingleObject(hMutex, 15000);
    if (wait != WAIT_OBJECT_0 && wait != WAIT_ABANDONED) {
      ::MessageBox(nullptr,
                   L"GMWF is still closing (or already open). Please wait a few seconds and try again.",
                   L"GMWF", MB_OK | MB_ICONINFORMATION);
      ::CloseHandle(hMutex);
      ::CoUninitialize();
      return 0;
    }
    // Now owned by this copy.
  }
  // ─────────────────────────────────────────────────────────────────────────
#endif

  flutter::DartProject project(L"data");
  // Keep the Dart UI on its own thread, so window messages (taskbar click, restore, focus)
  // are never held up while a screen is busy (2026-12-05: the window stayed behind other
  // apps). This is today's default; pinned so a Flutter upgrade cannot silently merge them.
  project.set_ui_thread_policy(flutter::UIThreadPolicy::RunOnSeparateThread);

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  int exit_code = EXIT_SUCCESS;
  {
    // Scoped so the Flutter engine (and the Dart isolate holding the Hive files) is shut
    // down BEFORE the single-instance mutex is released below.
    FlutterWindow window(project);
    Win32Window::Point origin(10, 10);
    Win32Window::Size size(1280, 720);
    if (!window.Create(L"GMWF", origin, size)) {
      exit_code = EXIT_FAILURE;
    } else {
      window.SetQuitOnClose(true);

      ::MSG msg;
      while (::GetMessage(&msg, nullptr, 0, 0)) {
        ::TranslateMessage(&msg);
        ::DispatchMessage(&msg);
      }
    }
  }

  if (hMutex) {
    ::ReleaseMutex(hMutex);
    ::CloseHandle(hMutex);
    hMutex = nullptr;
  }

  ::CoUninitialize();
  return exit_code;
}