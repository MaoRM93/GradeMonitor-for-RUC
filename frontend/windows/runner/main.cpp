#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <string>
#include <vector>

#include "flutter_window.h"
#include "schedule_widget_window.h"
#include "utils.h"
#include "widget_host_ipc.h"
#include "widget_snapshot_store.h"

namespace {

constexpr wchar_t kSingleInstanceMutexName[] =
    L"Local\\GradeMonitor-7B8A9C0D1E2F3A4B5C6D7E8F9A0B1C2D";
constexpr wchar_t kWindowClassName[] = L"FLUTTER_RUNNER_WIN32_WINDOW";
constexpr wchar_t kWindowTitle[] = L"GradeMonitor";

struct WidgetHostWatchParams {
  HANDLE exit_event = nullptr;
  DWORD main_thread_id = 0;
};

DWORD WINAPI WidgetHostWatchThreadProc(LPVOID param) {
  auto* params = static_cast<WidgetHostWatchParams*>(param);
  if (params == nullptr) return 0;
  if (params->exit_event != nullptr) {
    ::WaitForSingleObject(params->exit_event, INFINITE);
    ::PostThreadMessageW(params->main_thread_id, WM_QUIT, 0, 0);
  }
  delete params;
  return 0;
}

void LaunchMainAppFromWidgetHost() {
  wchar_t exe_path[MAX_PATH] = {};
  if (::GetModuleFileNameW(nullptr, exe_path, MAX_PATH) > 0) {
    std::wstring cmdline = L"\"" + std::wstring(exe_path) + L"\"";
    STARTUPINFOW startup{};
    startup.cb = sizeof(startup);
    PROCESS_INFORMATION process{};
    if (::CreateProcessW(exe_path, cmdline.data(), nullptr, nullptr, FALSE, 0,
                         nullptr, nullptr, &startup, &process)) {
      ::CloseHandle(process.hThread);
      ::CloseHandle(process.hProcess);
    }
  }
  ::PostQuitMessage(0);
}

// Lightweight native-only process that keeps the desktop timetable widget
// alive after the main app quits ("退出但保留小组件").
int RunWidgetHost() {
  HANDLE host_mutex =
      ::CreateMutexW(nullptr, TRUE, widget_host_ipc::kMutexName);
  if (host_mutex != nullptr && ::GetLastError() == ERROR_ALREADY_EXISTS) {
    ::CloseHandle(host_mutex);
    // Another host is already keeping the widget alive; report readiness so
    // the main app can finish its handoff cleanly.
    HANDLE existing_ready = ::CreateEventW(nullptr, FALSE, FALSE,
                                           widget_host_ipc::kReadyEventName);
    if (existing_ready != nullptr) {
      ::SetEvent(existing_ready);
      ::CloseHandle(existing_ready);
    }
    return EXIT_SUCCESS;
  }

  HANDLE exit_event = ::CreateEventW(nullptr, FALSE, FALSE,
                                     widget_host_ipc::kExitEventName);
  HANDLE ready_event = ::CreateEventW(nullptr, FALSE, FALSE,
                                      widget_host_ipc::kReadyEventName);
  if (exit_event != nullptr) ::ResetEvent(exit_event);

  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  int exit_code = EXIT_SUCCESS;
  if (!LoadWidgetConfigEnabledFromDiskStore()) {
    exit_code = EXIT_SUCCESS;
  } else {
    ScheduleWidgetWindow widget;
    widget.SetDeepLinkCallback(
        [](const std::string& /*deep_link*/) { LaunchMainAppFromWidgetHost(); });
    ScheduleWidgetSnapshot snapshot;
    if (LoadWidgetSnapshotFromDiskStore(snapshot)) {
      widget.UpdateSnapshot(snapshot);
    }
    if (!widget.CreateAndShow()) {
      exit_code = EXIT_FAILURE;
    } else {
      auto* watch_params = new WidgetHostWatchParams{
          exit_event, ::GetCurrentThreadId()};
      HANDLE watcher = ::CreateThread(nullptr, 0, WidgetHostWatchThreadProc,
                                      watch_params, 0, nullptr);
      if (watcher == nullptr) {
        delete watch_params;
      } else {
        ::CloseHandle(watcher);
      }
      if (ready_event != nullptr) ::SetEvent(ready_event);

      ::MSG msg;
      while (::GetMessageW(&msg, nullptr, 0, 0)) {
        ::TranslateMessage(&msg);
        ::DispatchMessageW(&msg);
      }
      widget.Destroy();
    }
  }

  if (ready_event != nullptr) ::CloseHandle(ready_event);
  if (exit_event != nullptr) ::CloseHandle(exit_event);
  if (host_mutex != nullptr) {
    ::ReleaseMutex(host_mutex);
    ::CloseHandle(host_mutex);
  }
  ::CoUninitialize();
  return exit_code;
}

// Wait briefly for the first instance to create its window, then activate it.
void FocusExistingInstance() {
  HWND window = nullptr;
  for (int attempt = 0; attempt < 30 && window == nullptr; ++attempt) {
    window = ::FindWindowW(kWindowClassName, kWindowTitle);
    if (window == nullptr) {
      window = ::FindWindowW(nullptr, kWindowTitle);
    }
    if (window == nullptr) {
      ::Sleep(100);
    }
  }

  if (window == nullptr) {
    return;
  }

  if (::IsIconic(window)) {
    ::ShowWindow(window, SW_RESTORE);
  } else {
    ::ShowWindow(window, SW_SHOW);
  }
  if (!::SetForegroundWindow(window)) {
    ::FlashWindow(window, TRUE);
  }
  ::BringWindowToTop(window);
  ::SetFocus(window);
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  std::vector<std::string> command_line_arguments = GetCommandLineArguments();
  for (const std::string& arg : command_line_arguments) {
    if (arg == "--widget-only") {
      return RunWidgetHost();
    }
  }

  // Block a second instance before Flutter or the Python backend starts.
  ::SetLastError(ERROR_SUCCESS);
  HANDLE single_instance_mutex =
      ::CreateMutexW(nullptr, FALSE, kSingleInstanceMutexName);
  const DWORD mutex_error = ::GetLastError();
  if (mutex_error == ERROR_ALREADY_EXISTS ||
      mutex_error == ERROR_ACCESS_DENIED) {
    FocusExistingInstance();
    if (single_instance_mutex != nullptr) {
      ::CloseHandle(single_instance_mutex);
    }
    return EXIT_SUCCESS;
  }

  // If a detached widget host is running (from "退出但保留小组件"), ask it to
  // exit before this app instance takes over the widget, avoiding duplicates.
  {
    HANDLE host_exit = ::OpenEventW(EVENT_MODIFY_STATE, FALSE,
                                    widget_host_ipc::kExitEventName);
    if (host_exit != nullptr) {
      ::SetEvent(host_exit);
      ::CloseHandle(host_exit);
      HANDLE host_mutex = ::OpenMutexW(SYNCHRONIZE, FALSE,
                                      widget_host_ipc::kMutexName);
      if (host_mutex != nullptr) {
        ::WaitForSingleObject(host_mutex, 1500);
        ::CloseHandle(host_mutex);
      }
    }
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

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"GradeMonitor", origin, size)) {
    if (single_instance_mutex != nullptr) {
      ::CloseHandle(single_instance_mutex);
    }
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  window.Destroy();
  if (single_instance_mutex != nullptr) {
    ::CloseHandle(single_instance_mutex);
  }
  ::CoUninitialize();
  return EXIT_SUCCESS;
}
