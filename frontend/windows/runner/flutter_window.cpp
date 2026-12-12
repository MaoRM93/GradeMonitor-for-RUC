#include "flutter_window.h"

#include <optional>
#include <cstring>
#include <dwmapi.h>

namespace {
constexpr UINT kRefreshBackdrop = WM_APP + 0x4A;

// Let window_manager finish changing the frame before restoring the backdrop.
void ScheduleBackdrop(HWND window) {
  PostMessageW(window, kRefreshBackdrop, 0, 0);
}

bool ApplyAccent(HWND window) {
  struct Accent { int state; int flags; DWORD tint; int animation; };
  struct Data { int attribute; void* value; SIZE_T size; };
  using Apply = BOOL(WINAPI*)(HWND, Data*);
  auto proc = GetProcAddress(GetModuleHandleW(L"user32.dll"),
                             "SetWindowCompositionAttribute");
  if (!proc) return false;
  Apply apply = nullptr;
  static_assert(sizeof(apply) == sizeof(proc), "Unexpected pointer size");
  std::memcpy(&apply, &proc, sizeof(apply));
  // Use a low-opacity neutral tint. An alpha of zero disables acrylic.
  Accent accent = {4, 0, 0x18808080, 0};
  Data data = {19, &accent, sizeof(accent)};
  return apply(window, &data) != FALSE;
}

void ApplySidebarBackdrop(HWND window) {
  const MARGINS glass = {-1, -1, -1, -1};
  DwmExtendFrameIntoClientArea(window, &glass);
  // Apply the accent directly on the host HWND. A successful system backdrop
  // attribute alone does not guarantee visible blur behind a Flutter child.
  if (ApplyAccent(window)) return;

  constexpr DWORD backdrop_attribute = 38;  // DWMWA_SYSTEMBACKDROP_TYPE
  const int acrylic = 3;  // DWMSBT_TRANSIENTWINDOW
  if (FAILED(DwmSetWindowAttribute(window, backdrop_attribute, &acrylic,
                                   sizeof(acrylic)))) {
    OutputDebugStringW(L"GradeMonitor: acrylic unavailable\n");
  }
}
}  // namespace

#include "flutter/generated_plugin_registrant.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
    ScheduleBackdrop(GetHandle());
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == kRefreshBackdrop) {
    ApplySidebarBackdrop(hwnd);
    return 0;
  }
  if (message == WM_DWMCOMPOSITIONCHANGED || message == WM_THEMECHANGED ||
      message == WM_SETTINGCHANGE || message == WM_STYLECHANGED ||
      (message == WM_SHOWWINDOW && wparam)) {
    ScheduleBackdrop(hwnd);
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
