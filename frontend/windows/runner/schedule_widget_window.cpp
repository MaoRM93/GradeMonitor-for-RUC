#include "schedule_widget_window.h"

#include <dwmapi.h>
#include <shlobj.h>

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <sstream>
#include <string>
#include <utility>
#include <vector>

// Work around NOMINMAX + GdiplusTypes.h on MSVC.
namespace Gdiplus {
using std::max;
using std::min;
}  // namespace Gdiplus
#include <gdiplus.h>

namespace {

constexpr wchar_t kWidgetClassName[] = L"GradeMonitorScheduleWidgetWindow";
constexpr int kLogicalWidth = 360;
constexpr int kLogicalHeight = 180;
constexpr int kLogicalHeaderHeight = 40;
constexpr int kLogicalHorizontalPad = 14;
constexpr int kLogicalBottomPad = 10;
constexpr int kLogicalCardHeight = 52;
constexpr int kLogicalCardGap = 8;
constexpr int kLogicalCardRadius = 10;
constexpr float kMinUserScale = 0.75f;
constexpr float kMaxUserScale = 1.25f;
constexpr int kLogicalResizeGrip = 14;
constexpr UINT_PTR kRefreshTimerId = 1001;
constexpr UINT_PTR kSaveTimerId = 1002;
constexpr UINT kSaveDebounceMs = 600;

#ifndef PBT_APMRESUMEAUTOMATIC
#define PBT_APMRESUMEAUTOMATIC 0x0012
#endif
#ifndef PBT_APMRESUMESUSPEND
#define PBT_APMRESUMESUSPEND 0x0007
#endif
#ifndef WDA_EXCLUDEFROMCAPTURE
#define WDA_EXCLUDEFROMCAPTURE 0x00000011
#endif

// Software frosted-glass parameters. Capturing + blurring the desktop behind
// the card (with the card excluded from capture) gives a blur that is clipped
// cleanly to the anti-aliased rounded path, unlike DWM accent blur which always
// paints a rectangular blur layer outside the rounded corners.
constexpr int kBlurDownscaleLogical = 3;  // logical px per blurred sample
constexpr int kBlurBoxRadius = 2;
constexpr int kBlurPasses = 3;

bool CaptureFrostedBackdrop(const RECT& rect, int width, int height,
                            float dpi_scale, uint32_t surface_argb,
                            BYTE tint_strength,
                            std::vector<uint32_t>& out_pixels) {
  if (width <= 0 || height <= 0) return false;

  HDC screen_dc = ::GetDC(nullptr);
  if (screen_dc == nullptr) return false;

  BITMAPINFO info{};
  info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  info.bmiHeader.biWidth = width;
  info.bmiHeader.biHeight = -height;  // top-down DIB
  info.bmiHeader.biPlanes = 1;
  info.bmiHeader.biBitCount = 32;
  info.bmiHeader.biCompression = BI_RGB;

  void* bits = nullptr;
  HBITMAP dib = ::CreateDIBSection(screen_dc, &info, DIB_RGB_COLORS, &bits,
                                   nullptr, 0);
  if (dib == nullptr || bits == nullptr) {
    if (dib != nullptr) ::DeleteObject(dib);
    ::ReleaseDC(nullptr, screen_dc);
    return false;
  }

  HDC mem_dc = ::CreateCompatibleDC(screen_dc);
  if (mem_dc == nullptr) {
    ::DeleteObject(dib);
    ::ReleaseDC(nullptr, screen_dc);
    return false;
  }
  HGDIOBJ old_bitmap = ::SelectObject(mem_dc, dib);
  const bool blt_ok =
      ::BitBlt(mem_dc, 0, 0, width, height, screen_dc, rect.left, rect.top,
               SRCCOPY) != 0;

  bool ok = false;
  if (blt_ok) {
    int cell = static_cast<int>(
        std::lround(static_cast<float>(kBlurDownscaleLogical) * dpi_scale));
    if (cell < 1) cell = 1;
    const int down_w = std::max(1, (width + cell - 1) / cell);
    const int down_h = std::max(1, (height + cell - 1) / cell);

    std::vector<float> small(static_cast<size_t>(down_w) * down_h * 3, 0.0f);
    const uint8_t* src = static_cast<const uint8_t*>(bits);
    const int stride = width * 4;
    for (int dy = 0; dy < down_h; ++dy) {
      const int y0 = dy * cell;
      const int y1 = std::min(height, y0 + cell);
      for (int dx = 0; dx < down_w; ++dx) {
        const int x0 = dx * cell;
        const int x1 = std::min(width, x0 + cell);
        long sum_r = 0;
        long sum_g = 0;
        long sum_b = 0;
        int count = 0;
        for (int y = y0; y < y1; ++y) {
          const uint8_t* row = src + static_cast<size_t>(y) * stride;
          for (int x = x0; x < x1; ++x) {
            sum_b += row[x * 4 + 0];
            sum_g += row[x * 4 + 1];
            sum_r += row[x * 4 + 2];
            ++count;
          }
        }
        const float inv = count > 0 ? 1.0f / static_cast<float>(count) : 0.0f;
        const size_t idx = (static_cast<size_t>(dy) * down_w + dx) * 3;
        small[idx + 0] = static_cast<float>(sum_r) * inv;
        small[idx + 1] = static_cast<float>(sum_g) * inv;
        small[idx + 2] = static_cast<float>(sum_b) * inv;
      }
    }

    std::vector<float> temp(small.size(), 0.0f);
    const int radius = std::max(1, kBlurBoxRadius);
    for (int pass = 0; pass < kBlurPasses; ++pass) {
      // Horizontal pass: small -> temp.
      for (int y = 0; y < down_h; ++y) {
        for (int x = 0; x < down_w; ++x) {
          float sum[3] = {0.0f, 0.0f, 0.0f};
          float count = 0.0f;
          for (int k = -radius; k <= radius; ++k) {
            const int sx = std::clamp(x + k, 0, down_w - 1);
            const size_t id = (static_cast<size_t>(y) * down_w + sx) * 3;
            sum[0] += small[id + 0];
            sum[1] += small[id + 1];
            sum[2] += small[id + 2];
            count += 1.0f;
          }
          const size_t oid = (static_cast<size_t>(y) * down_w + x) * 3;
          temp[oid + 0] = sum[0] / count;
          temp[oid + 1] = sum[1] / count;
          temp[oid + 2] = sum[2] / count;
        }
      }
      // Vertical pass: temp -> small.
      for (int y = 0; y < down_h; ++y) {
        for (int x = 0; x < down_w; ++x) {
          float sum[3] = {0.0f, 0.0f, 0.0f};
          float count = 0.0f;
          for (int k = -radius; k <= radius; ++k) {
            const int sy = std::clamp(y + k, 0, down_h - 1);
            const size_t id = (static_cast<size_t>(sy) * down_w + x) * 3;
            sum[0] += temp[id + 0];
            sum[1] += temp[id + 1];
            sum[2] += temp[id + 2];
            count += 1.0f;
          }
          const size_t oid = (static_cast<size_t>(y) * down_w + x) * 3;
          small[oid + 0] = sum[0] / count;
          small[oid + 1] = sum[1] / count;
          small[oid + 2] = sum[2] / count;
        }
      }
    }

    const float weight =
        static_cast<float>(tint_strength) / 255.0f;
    const float inv_weight = 1.0f - weight;
    const float surface_r = static_cast<float>((surface_argb >> 16) & 0xFF);
    const float surface_g = static_cast<float>((surface_argb >> 8) & 0xFF);
    const float surface_b = static_cast<float>(surface_argb & 0xFF);

    out_pixels.resize(static_cast<size_t>(width) * height);
    for (int y = 0; y < height; ++y) {
      float fy = (static_cast<float>(y) + 0.5f) / static_cast<float>(cell) -
                 0.5f;
      fy = std::clamp(fy, 0.0f, static_cast<float>(down_h - 1));
      const int y0 = static_cast<int>(std::floor(fy));
      const int y1 = std::min(down_h - 1, y0 + 1);
      const float ty = fy - static_cast<float>(y0);
      for (int x = 0; x < width; ++x) {
        float fx =
            (static_cast<float>(x) + 0.5f) / static_cast<float>(cell) - 0.5f;
        fx = std::clamp(fx, 0.0f, static_cast<float>(down_w - 1));
        const int x0 = static_cast<int>(std::floor(fx));
        const int x1 = std::min(down_w - 1, x0 + 1);
        const float tx = fx - static_cast<float>(x0);

        const size_t i00 = (static_cast<size_t>(y0) * down_w + x0) * 3;
        const size_t i10 = (static_cast<size_t>(y0) * down_w + x1) * 3;
        const size_t i01 = (static_cast<size_t>(y1) * down_w + x0) * 3;
        const size_t i11 = (static_cast<size_t>(y1) * down_w + x1) * 3;

        const float w00 = (1.0f - tx) * (1.0f - ty);
        const float w10 = tx * (1.0f - ty);
        const float w01 = (1.0f - tx) * ty;
        const float w11 = tx * ty;

        const float blur_r = small[i00 + 0] * w00 + small[i10 + 0] * w10 +
                             small[i01 + 0] * w01 + small[i11 + 0] * w11;
        const float blur_g = small[i00 + 1] * w00 + small[i10 + 1] * w10 +
                             small[i01 + 1] * w01 + small[i11 + 1] * w11;
        const float blur_b = small[i00 + 2] * w00 + small[i10 + 2] * w10 +
                             small[i01 + 2] * w01 + small[i11 + 2] * w11;

        const int r = std::clamp(
            static_cast<int>(std::lround(blur_r * inv_weight +
                                         surface_r * weight)),
            0, 255);
        const int g = std::clamp(
            static_cast<int>(std::lround(blur_g * inv_weight +
                                         surface_g * weight)),
            0, 255);
        const int b = std::clamp(
            static_cast<int>(std::lround(blur_b * inv_weight +
                                         surface_b * weight)),
            0, 255);
        out_pixels[static_cast<size_t>(y) * width + x] =
            0xFF000000u | (static_cast<uint32_t>(r) << 16) |
            (static_cast<uint32_t>(g) << 8) | static_cast<uint32_t>(b);
      }
    }
    ok = true;
  }

  ::SelectObject(mem_dc, old_bitmap);
  ::DeleteObject(dib);
  ::DeleteDC(mem_dc);
  ::ReleaseDC(nullptr, screen_dc);
  return ok;
}

constexpr wchar_t kPersonalizeRegKey[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize";
constexpr wchar_t kAppsUseLightThemeValue[] = L"AppsUseLightTheme";

std::wstring GetAppDataGradeMonitorDir() {
  PWSTR raw_path = nullptr;
  if (FAILED(::SHGetKnownFolderPath(FOLDERID_RoamingAppData, 0, nullptr,
                                    &raw_path)) ||
      raw_path == nullptr) {
    return L"";
  }
  std::wstring dir(raw_path);
  ::CoTaskMemFree(raw_path);
  if (!dir.empty() && dir.back() != L'\\') {
    dir.push_back(L'\\');
  }
  dir += L"GradeMonitor";
  return dir;
}

std::wstring GetPositionFilePath() {
  std::wstring dir = GetAppDataGradeMonitorDir();
  if (dir.empty()) return L"";
  return dir + L"\\widget_position.json";
}

void EnsureDirectoryExists(const std::wstring& dir) {
  if (dir.empty()) return;
  ::SHCreateDirectoryExW(nullptr, dir.c_str(), nullptr);
}

bool IsSystemLightTheme() {
  DWORD value = 1;
  DWORD size = sizeof(value);
  LSTATUS status = ::RegGetValueW(
      HKEY_CURRENT_USER, kPersonalizeRegKey, kAppsUseLightThemeValue,
      RRF_RT_REG_DWORD, nullptr, &value, &size);
  if (status != ERROR_SUCCESS) {
    return true;
  }
  return value != 0;
}

int64_t GetCurrentUtcMs() {
  FILETIME ft{};
  ::GetSystemTimeAsFileTime(&ft);
  ULARGE_INTEGER uli{};
  uli.LowPart = ft.dwLowDateTime;
  uli.HighPart = ft.dwHighDateTime;
  constexpr uint64_t kEpochDiff100Ns = 116444736000000000ULL;
  if (uli.QuadPart < kEpochDiff100Ns) return 0;
  return static_cast<int64_t>((uli.QuadPart - kEpochDiff100Ns) / 10000ULL);
}

int64_t GetNextLocalMidnightUtcMs() {
  SYSTEMTIME local_now{};
  ::GetLocalTime(&local_now);
  local_now.wHour = 0;
  local_now.wMinute = 0;
  local_now.wSecond = 0;
  local_now.wMilliseconds = 0;

  FILETIME local_ft{};
  if (!::SystemTimeToFileTime(&local_now, &local_ft)) {
    return GetCurrentUtcMs() + 3600LL * 1000LL;
  }
  ULARGE_INTEGER uli{};
  uli.LowPart = local_ft.dwLowDateTime;
  uli.HighPart = local_ft.dwHighDateTime;
  uli.QuadPart += 24ULL * 3600ULL * 10000000ULL;  // +1 day in 100ns units
  local_ft.dwLowDateTime = uli.LowPart;
  local_ft.dwHighDateTime = uli.HighPart;

  FILETIME utc_ft{};
  if (!::LocalFileTimeToFileTime(&local_ft, &utc_ft)) {
    return GetCurrentUtcMs() + 3600LL * 1000LL;
  }
  uli.LowPart = utc_ft.dwLowDateTime;
  uli.HighPart = utc_ft.dwHighDateTime;
  constexpr uint64_t kEpochDiff100Ns = 11644473600000ULL * 10000ULL;
  if (uli.QuadPart < kEpochDiff100Ns) {
    return GetCurrentUtcMs() + 3600LL * 1000LL;
  }
  return static_cast<int64_t>((uli.QuadPart - kEpochDiff100Ns) / 10000ULL);
}

bool UtcMsToLocalSystemTime(int64_t utc_ms, SYSTEMTIME& out_local) {
  if (utc_ms <= 0) return false;
  constexpr uint64_t kEpochDiff100Ns = 116444736000000000ULL;
  ULARGE_INTEGER uli{};
  uli.QuadPart =
      kEpochDiff100Ns + static_cast<uint64_t>(utc_ms) * 10000ULL;
  FILETIME utc_ft{};
  utc_ft.dwLowDateTime = uli.LowPart;
  utc_ft.dwHighDateTime = uli.HighPart;

  SYSTEMTIME utc_st{};
  if (!::FileTimeToSystemTime(&utc_ft, &utc_st)) return false;
  return ::SystemTimeToTzSpecificLocalTime(nullptr, &utc_st, &out_local) != 0;
}

bool IsUtcMsSameLocalDate(int64_t utc_ms, const SYSTEMTIME& local_today) {
  if (utc_ms <= 0) return true;
  SYSTEMTIME local_st{};
  if (!UtcMsToLocalSystemTime(utc_ms, local_st)) {
    return true;
  }
  return local_st.wYear == local_today.wYear &&
         local_st.wMonth == local_today.wMonth &&
         local_st.wDay == local_today.wDay;
}

std::wstring FormatChineseWeekday(WORD day_of_week) {
  switch (day_of_week) {
    case 0:
      return L"星期日";
    case 1:
      return L"星期一";
    case 2:
      return L"星期二";
    case 3:
      return L"星期三";
    case 4:
      return L"星期四";
    case 5:
      return L"星期五";
    case 6:
      return L"星期六";
    default:
      return L"";
  }
}

UINT QueryDpiForWindow(HWND hwnd) {
  using GetDpiForWindowFn = UINT(WINAPI*)(HWND);
  static auto get_dpi_fn = reinterpret_cast<GetDpiForWindowFn>(
      ::GetProcAddress(::GetModuleHandleW(L"user32.dll"), "GetDpiForWindow"));
  if (get_dpi_fn != nullptr && hwnd != nullptr) {
    UINT dpi = get_dpi_fn(hwnd);
    if (dpi >= 96) return dpi;
  }
  HDC hdc = ::GetDC(hwnd);
  UINT dpi = 96;
  if (hdc != nullptr) {
    int lx = ::GetDeviceCaps(hdc, LOGPIXELSX);
    if (lx > 0) dpi = static_cast<UINT>(lx);
    ::ReleaseDC(hwnd, hdc);
  }
  return dpi;
}

UINT QueryDpiForMonitor(HMONITOR mon, UINT fallback_dpi) {
  if (mon == nullptr) return fallback_dpi;
  using GetDpiForMonitorFn = HRESULT(WINAPI*)(HMONITOR, int, UINT*, UINT*);
  static HMODULE shcore = ::LoadLibraryW(L"shcore.dll");
  static auto get_dpi_for_monitor_fn =
      shcore != nullptr
          ? reinterpret_cast<GetDpiForMonitorFn>(
                ::GetProcAddress(shcore, "GetDpiForMonitor"))
          : nullptr;
  if (get_dpi_for_monitor_fn != nullptr) {
    UINT dpi_x = 0;
    UINT dpi_y = 0;
    // MDT_EFFECTIVE_DPI == 0
    if (SUCCEEDED(get_dpi_for_monitor_fn(mon, 0, &dpi_x, &dpi_y)) &&
        dpi_x >= 96) {
      return dpi_x;
    }
  }
  return fallback_dpi;
}

float ClampUserScale(float scale) {
  return std::max(kMinUserScale, std::min(kMaxUserScale, scale));
}

Gdiplus::Color ArgbToGdiColor(uint32_t argb) {
  return Gdiplus::Color(static_cast<BYTE>((argb >> 24) & 0xFF),
                        static_cast<BYTE>((argb >> 16) & 0xFF),
                        static_cast<BYTE>((argb >> 8) & 0xFF),
                        static_cast<BYTE>(argb & 0xFF));
}

Gdiplus::Color WithAlpha(uint32_t argb, BYTE alpha) {
  return Gdiplus::Color(alpha, static_cast<BYTE>((argb >> 16) & 0xFF),
                        static_cast<BYTE>((argb >> 8) & 0xFF),
                        static_cast<BYTE>(argb & 0xFF));
}

void AddRoundedRectPath(Gdiplus::GraphicsPath& path,
                        const Gdiplus::RectF& rect, float radius) {
  float d = radius * 2.0f;
  if (d > rect.Width) d = rect.Width;
  if (d > rect.Height) d = rect.Height;
  path.Reset();
  path.AddArc(rect.X, rect.Y, d, d, 180.0f, 90.0f);
  path.AddArc(rect.X + rect.Width - d, rect.Y, d, d, 270.0f, 90.0f);
  path.AddArc(rect.X + rect.Width - d, rect.Y + rect.Height - d, d, d, 0.0f,
              90.0f);
  path.AddArc(rect.X, rect.Y + rect.Height - d, d, d, 90.0f, 90.0f);
  path.CloseFigure();
}

void FocusMainWindow(HWND main_hwnd) {
  if (main_hwnd == nullptr || !::IsWindow(main_hwnd)) return;
  if (::IsIconic(main_hwnd)) {
    ::ShowWindow(main_hwnd, SW_RESTORE);
  } else {
    ::ShowWindow(main_hwnd, SW_SHOW);
  }
  ::SetForegroundWindow(main_hwnd);
  ::BringWindowToTop(main_hwnd);
  ::SetFocus(main_hwnd);
}

struct WorkerWEnumState {
  HWND worker_w = nullptr;
};

BOOL CALLBACK EnumWindowsForWorkerWProc(HWND hwnd, LPARAM lparam) {
  HWND shell_view = ::FindWindowExW(hwnd, nullptr, L"SHELLDLL_DefView", nullptr);
  if (shell_view != nullptr) {
    auto* state = reinterpret_cast<WorkerWEnumState*>(lparam);
    if (state != nullptr) {
      state->worker_w = ::FindWindowExW(nullptr, hwnd, L"WorkerW", nullptr);
    }
    return FALSE;
  }
  return TRUE;
}

bool ParseIntField(const std::string& json, const char* key, int& out_val) {
  std::string pattern = std::string("\"") + key + "\"";
  size_t pos = json.find(pattern);
  if (pos == std::string::npos) return false;
  pos = json.find(':', pos + pattern.size());
  if (pos == std::string::npos) return false;
  ++pos;
  while (pos < json.size() &&
         (json[pos] == ' ' || json[pos] == '\t' || json[pos] == '\r' ||
          json[pos] == '\n')) {
    ++pos;
  }
  if (pos >= json.size()) return false;
  char* end_ptr = nullptr;
  long parsed = std::strtol(json.c_str() + pos, &end_ptr, 10);
  if (end_ptr == json.c_str() + pos) return false;
  out_val = static_cast<int>(parsed);
  return true;
}

// Writes the whole payload and flushes it to stable storage before returning.
bool WriteAllBytesDurable(const std::wstring& path, const std::string& data) {
  HANDLE handle = ::CreateFileW(
      path.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS,
      FILE_ATTRIBUTE_NORMAL | FILE_FLAG_WRITE_THROUGH, nullptr);
  if (handle == INVALID_HANDLE_VALUE) return false;

  bool ok = true;
  const char* ptr = data.data();
  size_t remaining = data.size();
  while (remaining > 0) {
    const DWORD chunk = static_cast<DWORD>(
        remaining > (1u << 30) ? (1u << 30) : remaining);
    DWORD written = 0;
    if (!::WriteFile(handle, ptr, chunk, &written, nullptr) || written == 0) {
      ok = false;
      break;
    }
    ptr += written;
    remaining -= written;
  }
  if (ok && !::FlushFileBuffers(handle)) {
    ok = false;
  }
  ::CloseHandle(handle);
  return ok;
}

}  // namespace

ScheduleWidgetWindow::ScheduleWidgetWindow() {
  Gdiplus::GdiplusStartupInput startup_input;
  if (Gdiplus::GdiplusStartup(&gdiplus_token_, &startup_input, nullptr) ==
      Gdiplus::Ok) {
    gdiplus_initialized_ = true;
  }
}

ScheduleWidgetWindow::~ScheduleWidgetWindow() {
  Destroy();
  if (gdiplus_initialized_) {
    Gdiplus::GdiplusShutdown(gdiplus_token_);
    gdiplus_initialized_ = false;
  }
}

void ScheduleWidgetWindow::SetDeepLinkCallback(DeepLinkCallback callback) {
  deep_link_callback_ = std::move(callback);
}

void ScheduleWidgetWindow::SetMainWindow(HWND main_hwnd) {
  main_hwnd_ = main_hwnd;
}

bool ScheduleWidgetWindow::RegisterWindowClass() {
  WNDCLASSEXW wc{};
  if (::GetClassInfoExW(::GetModuleHandleW(nullptr), kWidgetClassName, &wc)) {
    return true;
  }
  wc.cbSize = sizeof(wc);
  wc.style = CS_HREDRAW | CS_VREDRAW;
  wc.lpfnWndProc = ScheduleWidgetWindow::WndProc;
  wc.hInstance = ::GetModuleHandleW(nullptr);
  wc.hCursor = ::LoadCursorW(nullptr, IDC_ARROW);
  wc.hbrBackground = nullptr;
  wc.lpszClassName = kWidgetClassName;
  return ::RegisterClassExW(&wc) != 0;
}

bool ScheduleWidgetWindow::CreateAndShow() {
  if (hwnd_ != nullptr && ::IsWindow(hwnd_)) {
    ::ShowWindow(hwnd_, SW_SHOWNOACTIVATE);
    EnforceBottomZOrder();
    return true;
  }

  if (!RegisterWindowClass()) {
    return false;
  }

  bool has_saved_pos = false;
  int x = 0;
  int y = 0;
  UINT saved_dpi = 0;
  float saved_scale = 1.0f;
  LoadSavedState(x, y, has_saved_pos, saved_dpi, saved_scale);
  user_scale_ = ClampUserScale(saved_scale);

  UINT fallback_dpi = QueryDpiForWindow(main_hwnd_);
  if (has_saved_pos) {
    POINT pt{x, y};
    HMONITOR target_mon = ::MonitorFromPoint(pt, MONITOR_DEFAULTTONEAREST);
    dpi_ = QueryDpiForMonitor(target_mon,
                              saved_dpi >= 96 ? saved_dpi : fallback_dpi);
  } else {
    dpi_ = fallback_dpi;
  }

  int width = ScalePx(kLogicalWidth);
  int height = ScalePx(kLogicalHeight);

  if (!has_saved_pos) {
    POINT pt{0, 0};
    HMONITOR mon = ::MonitorFromPoint(pt, MONITOR_DEFAULTTOPRIMARY);
    MONITORINFO mi{};
    mi.cbSize = sizeof(mi);
    if (::GetMonitorInfoW(mon, &mi)) {
      int margin = ::MulDiv(24, static_cast<int>(dpi_), 96);
      x = mi.rcWork.right - width - margin;
      y = mi.rcWork.top + margin;
    } else {
      x = 100;
      y = 100;
    }
  }

  // Use WS_EX_LAYERED | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE so the widget
  // renders true per-pixel alpha transparency with anti-aliased rounded
  // corners via UpdateLayeredWindow, stays out of the taskbar/Alt+Tab, and
  // never steals keyboard focus.
  DWORD ex_style = WS_EX_LAYERED | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE;
  DWORD style = WS_POPUP;

  hwnd_ = ::CreateWindowExW(ex_style, kWidgetClassName, L"", style, x, y,
                            width, height, nullptr, nullptr,
                            ::GetModuleHandleW(nullptr), this);
  if (hwnd_ == nullptr) {
    return false;
  }

  // Re-query DPI for the actual monitor the window landed on and restore
  // exact saved x/y so Per-Monitor DPI transitions cannot shift the widget.
  UINT actual_dpi = QueryDpiForWindow(hwnd_);
  if (actual_dpi != dpi_) {
    dpi_ = actual_dpi;
    width = ScalePx(kLogicalWidth);
    height = ScalePx(kLogicalHeight);
    ::SetWindowPos(hwnd_, HWND_BOTTOM, x, y, width, height,
                   SWP_NOACTIVATE | SWP_NOZORDER);
  }
  ClampToWorkArea(false);
  InvalidateBackdropCache();
  capture_exclusion_ready_ =
      ::SetWindowDisplayAffinity(hwnd_, WDA_EXCLUDEFROMCAPTURE) != FALSE;
  ApplyBackdrop();
  ApplyRoundedCorners();

  // Optional isolated WorkerW check (guarded; we keep top-level HWND_BOTTOM
  // as the primary reliable Z-order mechanism so Explorer restarts never
  // destroy our HWND).
  (void)TryFindDesktopWorkerW();

  RebuildVisibleItemsAndTimer();
  ::ShowWindow(hwnd_, SW_SHOWNOACTIVATE);
  EnforceBottomZOrder();
  RECT rc{};
  if (::GetClientRect(hwnd_, &rc)) {
    Paint(nullptr, rc);
  }
  return true;
}

void ScheduleWidgetWindow::Destroy() {
  if (hwnd_ != nullptr) {
    ::KillTimer(hwnd_, kRefreshTimerId);
    if (::IsWindow(hwnd_)) {
      ::DestroyWindow(hwnd_);
    }
    hwnd_ = nullptr;
  }
  capture_exclusion_ready_ = false;
  InvalidateBackdropCache();
}

bool ScheduleWidgetWindow::IsVisible() const {
  return hwnd_ != nullptr && ::IsWindow(hwnd_) && ::IsWindowVisible(hwnd_);
}

void ScheduleWidgetWindow::UpdateSnapshot(
    const ScheduleWidgetSnapshot& snapshot) {
  snapshot_ = snapshot;
  scroll_offset_ = 0.0f;
  RebuildVisibleItemsAndTimer();
  if (hwnd_ != nullptr && ::IsWindow(hwnd_)) {
    RECT rc{};
    if (::GetClientRect(hwnd_, &rc)) {
      Paint(nullptr, rc);
    }
  }
}

void ScheduleWidgetWindow::ClearSnapshot() {
  snapshot_ = ScheduleWidgetSnapshot{};
  snapshot_.empty_state_text = L"点击登录";
  scroll_offset_ = 0.0f;
  RebuildVisibleItemsAndTimer();
  if (hwnd_ != nullptr && ::IsWindow(hwnd_)) {
    RECT rc{};
    if (::GetClientRect(hwnd_, &rc)) {
      Paint(nullptr, rc);
    }
  }
}

HWND ScheduleWidgetWindow::TryFindDesktopWorkerW() const {
  HWND progman = ::FindWindowW(L"Progman", L"Program Manager");
  if (progman == nullptr) {
    return nullptr;
  }
  DWORD_PTR result = 0;
  ::SendMessageTimeoutW(progman, 0x052C, 0xD, 0x1, SMTO_NORMAL, 250, &result);
  WorkerWEnumState state{};
  ::EnumWindows(EnumWindowsForWorkerWProc, reinterpret_cast<LPARAM>(&state));
  if (state.worker_w != nullptr && ::IsWindow(state.worker_w)) {
    return state.worker_w;
  }
  return nullptr;
}

void ScheduleWidgetWindow::EnforceBottomZOrder() {
  if (hwnd_ == nullptr || !::IsWindow(hwnd_)) return;
  ::SetWindowPos(hwnd_, HWND_BOTTOM, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
}

void ScheduleWidgetWindow::ApplyRoundedCorners() {
  if (hwnd_ == nullptr || !::IsWindow(hwnd_)) return;
  // Clear any legacy 1-bit HRGN mask so anti-aliased rounded corners are
  // rendered purely via UpdateLayeredWindow per-pixel alpha.
  ::SetWindowRgn(hwnd_, nullptr, FALSE);
}

void ScheduleWidgetWindow::ApplyBackdrop() {
  constexpr DWORD kDarkMode = 20;
  const BOOL dark = IsDarkThemeActive();
  ::DwmSetWindowAttribute(hwnd_, kDarkMode, &dark, sizeof(dark));
  HIGHCONTRASTW contrast{};
  contrast.cbSize = sizeof(contrast);
  const bool high_contrast =
      ::SystemParametersInfoW(SPI_GETHIGHCONTRAST, sizeof(contrast), &contrast,
                              0) &&
      (contrast.dwFlags & HCF_HIGHCONTRASTON) != 0;
  DWORD transparency = 1;
  DWORD size = sizeof(transparency);
  ::RegGetValueW(HKEY_CURRENT_USER, kPersonalizeRegKey, L"EnableTransparency",
                 RRF_RT_REG_DWORD, nullptr, &transparency, &size);
  backdrop_enabled_ = !high_contrast && transparency != 0;

  // Deliberately do NOT use SetWindowCompositionAttribute / DWM accent blur
  // here. It only blurs the full rectangular window (leaking square corners
  // outside the rounded card) and, combined with UpdateLayeredWindow, causes
  // continuous flicker. The frosted backdrop is rendered in Paint() instead by
  // capturing and blurring the desktop behind the card.
  InvalidateBackdropCache();
}

void ScheduleWidgetWindow::InvalidateBackdropCache() {
  backdrop_cache_valid_ = false;
  backdrop_pixels_.clear();
}

bool ScheduleWidgetWindow::EnsureBackdropCache(int width, int height,
                                               uint32_t surface_argb) {
  if (hwnd_ == nullptr || !::IsWindow(hwnd_)) return false;
  RECT wr{};
  if (!::GetWindowRect(hwnd_, &wr)) return false;
  const bool dark = IsDarkThemeActive();
  const BYTE tint_strength =
      static_cast<BYTE>(dark ? 160 : 178);
  if (backdrop_cache_valid_ && backdrop_cache_width_ == width &&
      backdrop_cache_height_ == height &&
      backdrop_cache_surface_ == surface_argb &&
      backdrop_cache_tint_ == tint_strength &&
      ::EqualRect(&wr, &backdrop_cache_rect_)) {
    return true;
  }
  const float dpi_scale =
      static_cast<float>(dpi_) * user_scale_ / 96.0f;
  std::vector<uint32_t> pixels;
  if (!CaptureFrostedBackdrop(wr, width, height, dpi_scale, surface_argb,
                              tint_strength, pixels)) {
    backdrop_cache_valid_ = false;
    backdrop_pixels_.clear();
    return false;
  }
  backdrop_pixels_ = std::move(pixels);
  backdrop_cache_width_ = width;
  backdrop_cache_height_ = height;
  backdrop_cache_surface_ = surface_argb;
  backdrop_cache_tint_ = tint_strength;
  backdrop_cache_rect_ = wr;
  backdrop_cache_valid_ = true;
  return true;
}

void ScheduleWidgetWindow::ApplyDpiAndSize(UINT dpi) {
  dpi_ = dpi >= 96 ? dpi : 96;
  if (hwnd_ == nullptr || !::IsWindow(hwnd_)) return;
  int width = ScalePx(kLogicalWidth);
  int height = ScalePx(kLogicalHeight);
  ::SetWindowPos(hwnd_, HWND_BOTTOM, 0, 0, width, height,
                 SWP_NOMOVE | SWP_NOACTIVATE | SWP_NOZORDER);
  ApplyRoundedCorners();
}

void ScheduleWidgetWindow::LoadSavedState(int& out_x, int& out_y,
                                          bool& out_has_pos, UINT& out_dpi,
                                          float& out_scale) const {
  out_x = 0;
  out_y = 0;
  out_has_pos = false;
  out_dpi = 0;
  out_scale = 1.0f;

  std::wstring pos_path = GetPositionFilePath();
  if (pos_path.empty()) return;

  std::ifstream file(pos_path, std::ios::binary);
  if (!file.is_open()) return;

  std::ostringstream ss;
  ss << file.rdbuf();
  std::string content = ss.str();

  int px = 0;
  int py = 0;
  if (ParseIntField(content, "x", px) && ParseIntField(content, "y", py)) {
    out_x = px;
    out_y = py;
    out_has_pos = true;
  }
  int saved_dpi = 0;
  if (ParseIntField(content, "dpi", saved_dpi) && saved_dpi >= 96) {
    out_dpi = static_cast<UINT>(saved_dpi);
  }
  int scale_pct = 0;
  if (ParseIntField(content, "scale", scale_pct) && scale_pct > 0) {
    out_scale = ClampUserScale(static_cast<float>(scale_pct) / 100.0f);
  }
}

void ScheduleWidgetWindow::SavePosition(int x, int y) {
  const int scale_pct = static_cast<int>(std::lround(user_scale_ * 100.0f));
  if (has_last_saved_state_ && x == last_saved_x_ && y == last_saved_y_ &&
      dpi_ == last_saved_dpi_ && scale_pct == last_saved_scale_pct_) {
    return;
  }

  const std::wstring dir = GetAppDataGradeMonitorDir();
  if (dir.empty()) return;
  EnsureDirectoryExists(dir);
  const std::wstring path = GetPositionFilePath();
  if (path.empty()) return;
  const std::wstring tmp_path = path + L".tmp";

  std::ostringstream oss;
  oss << "{\"x\":" << x << ",\"y\":" << y << ",\"dpi\":" << dpi_
      << ",\"scale\":" << scale_pct << "}";
  const std::string payload = oss.str();

  // Write to a temp file first, flush it to disk, then atomically replace the
  // real file. Even a sudden power loss leaves either the old or new state,
  // never a truncated/corrupt file. No polling: this only runs on discrete
  // move/resize/session events.
  if (!WriteAllBytesDurable(tmp_path, payload)) {
    return;
  }
  if (!::MoveFileExW(tmp_path.c_str(), path.c_str(),
                     MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
    ::DeleteFileW(tmp_path.c_str());
    return;
  }

  has_last_saved_state_ = true;
  last_saved_x_ = x;
  last_saved_y_ = y;
  last_saved_dpi_ = dpi_;
  last_saved_scale_pct_ = scale_pct;
}

void ScheduleWidgetWindow::SaveCurrentPosition() {
  if (hwnd_ == nullptr || !::IsWindow(hwnd_)) return;
  RECT wr{};
  if (::GetWindowRect(hwnd_, &wr)) {
    SavePosition(wr.left, wr.top);
  }
}

void ScheduleWidgetWindow::ScheduleSaveDebounce() {
  if (hwnd_ == nullptr || !::IsWindow(hwnd_)) return;
  ::SetTimer(hwnd_, kSaveTimerId, kSaveDebounceMs, nullptr);
}

void ScheduleWidgetWindow::CancelSaveDebounce() {
  if (hwnd_ == nullptr || !::IsWindow(hwnd_)) return;
  ::KillTimer(hwnd_, kSaveTimerId);
}

void ScheduleWidgetWindow::ClampToWorkArea(bool save_position) {
  if (hwnd_ == nullptr || !::IsWindow(hwnd_)) return;
  RECT wr{};
  if (!::GetWindowRect(hwnd_, &wr)) return;

  int width = wr.right - wr.left;
  int height = wr.bottom - wr.top;
  HMONITOR mon = ::MonitorFromRect(&wr, MONITOR_DEFAULTTONEAREST);
  MONITORINFO mi{};
  mi.cbSize = sizeof(mi);
  if (!::GetMonitorInfoW(mon, &mi)) return;

  const RECT& work = mi.rcWork;
  int clamped_x = wr.left;
  int clamped_y = wr.top;
  if (clamped_x + width > work.right) clamped_x = work.right - width;
  if (clamped_y + height > work.bottom) clamped_y = work.bottom - height;
  if (clamped_x < work.left) clamped_x = work.left;
  if (clamped_y < work.top) clamped_y = work.top;

  if (clamped_x != wr.left || clamped_y != wr.top) {
    ::SetWindowPos(hwnd_, HWND_BOTTOM, clamped_x, clamped_y, 0, 0,
                   SWP_NOSIZE | SWP_NOACTIVATE | SWP_NOZORDER);
  }
  if (save_position) {
    SavePosition(clamped_x, clamped_y);
  }
}

void ScheduleWidgetWindow::RebuildVisibleItemsAndTimer() {
  visible_items_.clear();
  const int64_t now_utc_ms = GetCurrentUtcMs();
  std::vector<ScheduleWidgetItem> upcoming;
  for (const auto& item : snapshot_.items) {
    if (item.end_utc_ms > 0 && item.end_utc_ms <= now_utc_ms) {
      continue;
    }
    upcoming.push_back(item);
  }
  std::stable_sort(upcoming.begin(), upcoming.end(),
                   [](const ScheduleWidgetItem& a, const ScheduleWidgetItem& b) {
                     if (a.start_utc_ms != b.start_utc_ms) {
                       return a.start_utc_ms < b.start_utc_ms;
                     }
                     return a.end_utc_ms < b.end_utc_ms;
                   });

  if (!upcoming.empty()) {
    SYSTEMTIME target_date{};
    ::GetLocalTime(&target_date);
    if (upcoming.front().start_utc_ms > 0) {
      UtcMsToLocalSystemTime(upcoming.front().start_utc_ms, target_date);
    }
    for (const auto& item : upcoming) {
      if (item.start_utc_ms > 0 &&
          !IsUtcMsSameLocalDate(item.start_utc_ms, target_date)) {
        continue;
      }
      visible_items_.push_back(item);
    }
  }

  int list_height =
      ScalePx(kLogicalHeight) - HeaderHeightPx() - ScalePx(kLogicalBottomPad);
  int count = static_cast<int>(visible_items_.size());
  int content_height =
      count == 0
          ? 0
          : count * ScalePx(kLogicalCardHeight) +
                (count - 1) * ScalePx(kLogicalCardGap);
  max_scroll_offset_ =
      static_cast<float>(std::max(0, content_height - list_height));
  if (scroll_offset_ > max_scroll_offset_) {
    scroll_offset_ = max_scroll_offset_;
  }
  if (scroll_offset_ < 0.0f) {
    scroll_offset_ = 0.0f;
  }

  ScheduleNextRefreshTimer(now_utc_ms);
}

void ScheduleWidgetWindow::ScheduleNextRefreshTimer(int64_t now_utc_ms) {
  if (hwnd_ == nullptr || !::IsWindow(hwnd_)) return;
  ::KillTimer(hwnd_, kRefreshTimerId);

  int64_t next_target = GetNextLocalMidnightUtcMs();
  for (const auto& item : visible_items_) {
    if (item.end_utc_ms > now_utc_ms && item.end_utc_ms < next_target) {
      next_target = item.end_utc_ms;
    }
  }

  int64_t delay_ms = next_target - now_utc_ms + 250;
  if (delay_ms < 1000) delay_ms = 1000;
  constexpr int64_t kMaxTimerMs = 12LL * 3600LL * 1000LL;
  if (delay_ms > kMaxTimerMs) delay_ms = kMaxTimerMs;

  ::SetTimer(hwnd_, kRefreshTimerId, static_cast<UINT>(delay_ms), nullptr);
}

bool ScheduleWidgetWindow::IsDarkThemeActive() const {
  if (snapshot_.theme.mode == "dark") return true;
  if (snapshot_.theme.mode == "light") return false;
  return !IsSystemLightTheme();
}

int ScheduleWidgetWindow::HeaderHeightPx() const {
  return ScalePx(kLogicalHeaderHeight);
}

int ScheduleWidgetWindow::ScalePx(int logical_px) const {
  const float effective_dpi = static_cast<float>(dpi_) * user_scale_;
  return static_cast<int>(
      std::lround(static_cast<float>(logical_px) * effective_dpi / 96.0f));
}

float ScheduleWidgetWindow::ScalePxF(float logical_px) const {
  return logical_px * static_cast<float>(dpi_) * user_scale_ / 96.0f;
}

ScheduleWidgetWindow::ResizeCorner ScheduleWidgetWindow::HitTestResizeCorner(
    int x, int y) const {
  if (hwnd_ == nullptr || !::IsWindow(hwnd_)) return ResizeCorner::kNone;
  RECT rc{};
  if (!::GetClientRect(hwnd_, &rc)) return ResizeCorner::kNone;
  const int w = rc.right - rc.left;
  const int h = rc.bottom - rc.top;
  const int grip = ::MulDiv(kLogicalResizeGrip, static_cast<int>(dpi_), 96);

  const bool near_left = (x >= 0 && x <= grip);
  const bool near_right = (x >= w - grip && x <= w);
  const bool near_top = (y >= 0 && y <= grip);
  const bool near_bottom = (y >= h - grip && y <= h);

  if (near_top && near_left) return ResizeCorner::kTopLeft;
  if (near_top && near_right) return ResizeCorner::kTopRight;
  if (near_bottom && near_left) return ResizeCorner::kBottomLeft;
  if (near_bottom && near_right) return ResizeCorner::kBottomRight;
  return ResizeCorner::kNone;
}

void ScheduleWidgetWindow::HandleMouseWheel(WPARAM wparam) {
  if (max_scroll_offset_ <= 0.0f) return;
  int delta = GET_WHEEL_DELTA_WPARAM(wparam);
  float step = ScalePxF(36.0f);
  scroll_offset_ -= (static_cast<float>(delta) * step) /
                    static_cast<float>(WHEEL_DELTA);
  if (scroll_offset_ < 0.0f) scroll_offset_ = 0.0f;
  if (scroll_offset_ > max_scroll_offset_) scroll_offset_ = max_scroll_offset_;
  RECT rc{};
  if (::GetClientRect(hwnd_, &rc)) {
    Paint(nullptr, rc);
  }
}

void ScheduleWidgetWindow::HandleLeftButtonDown(LPARAM lparam) {
  int x = static_cast<short>(LOWORD(lparam));
  int y = static_cast<short>(HIWORD(lparam));
  pointer_down_ = true;
  active_resize_corner_ = HitTestResizeCorner(x, y);
  resize_start_scale_ = user_scale_;
  pointer_in_header_ =
      (active_resize_corner_ == ResizeCorner::kNone) && (y < HeaderHeightPx());
  is_dragging_ = false;
  ::GetCursorPos(&drag_start_cursor_);
  ::GetWindowRect(hwnd_, &drag_start_window_);
  ::SetCapture(hwnd_);
}

void ScheduleWidgetWindow::HandleMouseMove(LPARAM lparam) {
  (void)lparam;
  if (!pointer_down_) return;

  POINT cur{};
  ::GetCursorPos(&cur);
  int dx = cur.x - drag_start_cursor_.x;
  int dy = cur.y - drag_start_cursor_.y;

  if (active_resize_corner_ != ResizeCorner::kNone) {
    if (!is_dragging_) {
      int drag_x = std::max(2, ::GetSystemMetrics(SM_CXDRAG) / 2);
      int drag_y = std::max(2, ::GetSystemMetrics(SM_CYDRAG) / 2);
      if (std::abs(dx) < drag_x && std::abs(dy) < drag_y) {
        return;
      }
      is_dragging_ = true;
    }

    const int start_w = drag_start_window_.right - drag_start_window_.left;
    const int start_h = drag_start_window_.bottom - drag_start_window_.top;
    if (start_w <= 0 || start_h <= 0) return;

    int delta_w = 0;
    int delta_h = 0;
    switch (active_resize_corner_) {
      case ResizeCorner::kTopLeft:
        delta_w = -dx;
        delta_h = -dy;
        break;
      case ResizeCorner::kTopRight:
        delta_w = dx;
        delta_h = -dy;
        break;
      case ResizeCorner::kBottomLeft:
        delta_w = -dx;
        delta_h = dy;
        break;
      case ResizeCorner::kBottomRight:
        delta_w = dx;
        delta_h = dy;
        break;
      case ResizeCorner::kNone:
        return;
    }

    const float ratio_x = static_cast<float>(start_w + delta_w) /
                          static_cast<float>(start_w);
    const float ratio_y = static_cast<float>(start_h + delta_h) /
                          static_cast<float>(start_h);
    // Use the dominant axis change for smooth proportional corner scaling.
    const float ratio =
        (std::abs(ratio_x - 1.0f) >= std::abs(ratio_y - 1.0f)) ? ratio_x
                                                               : ratio_y;
    const float next_scale = ClampUserScale(resize_start_scale_ * ratio);
    if (std::fabs(next_scale - user_scale_) < 0.002f) {
      return;
    }

    user_scale_ = next_scale;
    const int new_w = ScalePx(kLogicalWidth);
    const int new_h = ScalePx(kLogicalHeight);

    int new_left = drag_start_window_.left;
    int new_top = drag_start_window_.top;
    if (active_resize_corner_ == ResizeCorner::kTopLeft ||
        active_resize_corner_ == ResizeCorner::kBottomLeft) {
      new_left = drag_start_window_.right - new_w;
    }
    if (active_resize_corner_ == ResizeCorner::kTopLeft ||
        active_resize_corner_ == ResizeCorner::kTopRight) {
      new_top = drag_start_window_.bottom - new_h;
    }

    ::SetWindowPos(hwnd_, HWND_BOTTOM, new_left, new_top, new_w, new_h,
                   SWP_NOACTIVATE | SWP_NOZORDER);
    ScheduleSaveDebounce();
    RebuildVisibleItemsAndTimer();
    RECT rc{};
    if (::GetClientRect(hwnd_, &rc)) {
      Paint(nullptr, rc);
    }
    return;
  }

  if (!pointer_in_header_) return;
  if (!is_dragging_) {
    int drag_x = std::max(4, ::GetSystemMetrics(SM_CXDRAG));
    int drag_y = std::max(4, ::GetSystemMetrics(SM_CYDRAG));
    if (std::abs(dx) < drag_x && std::abs(dy) < drag_y) {
      return;
    }
    is_dragging_ = true;
  }
  ::SetWindowPos(hwnd_, HWND_BOTTOM, drag_start_window_.left + dx,
                 drag_start_window_.top + dy, 0, 0,
                 SWP_NOSIZE | SWP_NOACTIVATE | SWP_NOZORDER | SWP_NOREDRAW);
  // Re-capture the wallpaper behind the new position so the frosted backdrop
  // stays accurate while dragging.
  RECT rc{};
  if (::GetClientRect(hwnd_, &rc)) {
    Paint(nullptr, rc);
  }
  ScheduleSaveDebounce();
}

void ScheduleWidgetWindow::HandleLeftButtonUp(LPARAM lparam) {
  (void)lparam;
  if (!pointer_down_) return;
  // Snapshot drag state before ReleaseCapture(): it synchronously delivers
  // WM_CAPTURECHANGED, which clears these flags.
  const bool was_dragging = is_dragging_;
  const bool was_resizing = (active_resize_corner_ != ResizeCorner::kNone);
  pointer_down_ = false;
  pointer_in_header_ = false;
  is_dragging_ = false;
  active_resize_corner_ = ResizeCorner::kNone;
  CancelSaveDebounce();
  ::ReleaseCapture();

  if (was_dragging || was_resizing) {
    ClampToWorkArea(true);
    SaveCurrentPosition();
    return;
  }

  POINT cur{};
  ::GetCursorPos(&cur);
  int dx = std::abs(cur.x - drag_start_cursor_.x);
  int dy = std::abs(cur.y - drag_start_cursor_.y);
  if (dx <= 6 && dy <= 6) {
    TriggerDeepLink();
  }
}

void ScheduleWidgetWindow::TriggerDeepLink() {
  FocusMainWindow(main_hwnd_);
  if (deep_link_callback_) {
    deep_link_callback_("grademonitor://schedule");
  }
}

void ScheduleWidgetWindow::Paint(HDC /*hdc*/, const RECT& client_rect) {
  if (!gdiplus_initialized_ || hwnd_ == nullptr || !::IsWindow(hwnd_)) return;
  int width = client_rect.right - client_rect.left;
  int height = client_rect.bottom - client_rect.top;
  if (width <= 0 || height <= 0) return;

  BITMAPINFO info{};
  info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  info.bmiHeader.biWidth = width;
  info.bmiHeader.biHeight = -height;  // top-down DIB
  info.bmiHeader.biPlanes = 1;
  info.bmiHeader.biBitCount = 32;
  info.bmiHeader.biCompression = BI_RGB;

  HDC screen_dc = ::GetDC(nullptr);
  if (screen_dc == nullptr) return;
  HDC mem_dc = ::CreateCompatibleDC(screen_dc);
  void* dib_bits = nullptr;
  HBITMAP dib = ::CreateDIBSection(screen_dc, &info, DIB_RGB_COLORS, &dib_bits,
                                   nullptr, 0);
  if (mem_dc == nullptr || dib == nullptr || dib_bits == nullptr) {
    if (dib != nullptr) ::DeleteObject(dib);
    if (mem_dc != nullptr) ::DeleteDC(mem_dc);
    ::ReleaseDC(nullptr, screen_dc);
    return;
  }
  HGDIOBJ old_bmp = ::SelectObject(mem_dc, dib);

  {
    Gdiplus::Bitmap offscreen(width, height, width * 4, PixelFormat32bppPARGB,
                              static_cast<BYTE*>(dib_bits));
    Gdiplus::Graphics g(&offscreen);
    g.SetSmoothingMode(Gdiplus::SmoothingModeAntiAlias);
    g.SetTextRenderingHint(Gdiplus::TextRenderingHintAntiAliasGridFit);
    g.SetPixelOffsetMode(Gdiplus::PixelOffsetModeHalf);

    // Fully transparent outside the anti-aliased rounded window path.
    g.Clear(Gdiplus::Color(0, 0, 0, 0));

    const bool dark = IsDarkThemeActive();
    const uint32_t surface_argb =
        dark ? snapshot_.theme.dark_surface : snapshot_.theme.light_surface;
    const uint32_t on_surface_argb = dark ? snapshot_.theme.dark_on_surface
                                          : snapshot_.theme.light_on_surface;
    const uint32_t primary_argb =
        dark ? snapshot_.theme.dark_primary : snapshot_.theme.light_primary;

    const float window_radius =
        ScalePxF(static_cast<float>(kLogicalCardRadius));
    const Gdiplus::RectF window_rect(0.0f, 0.0f, static_cast<float>(width),
                                     static_cast<float>(height));
    Gdiplus::GraphicsPath window_path;
    AddRoundedRectPath(window_path, window_rect, window_radius);

    // Frosted backdrop: blurred desktop pixels tinted with the surface color
    // and clipped strictly inside the anti-aliased rounded path, so no blur
    // layer leaks outside the corners.
    if (backdrop_enabled_ && capture_exclusion_ready_ &&
        EnsureBackdropCache(width, height, surface_argb)) {
      Gdiplus::Bitmap backdrop_bmp(
          width, height, width * 4, PixelFormat32bppARGB,
          reinterpret_cast<BYTE*>(backdrop_pixels_.data()));
      Gdiplus::TextureBrush backdrop_brush(&backdrop_bmp);
      g.FillPath(&backdrop_brush, &window_path);
    } else {
      const BYTE bg_alpha = backdrop_enabled_ ? (dark ? 200 : 208) : 255;
      Gdiplus::SolidBrush bg_brush(WithAlpha(surface_argb, bg_alpha));
      g.FillPath(&bg_brush, &window_path);
    }

    // Subtle 1px inner border improves edge definition on busy wallpapers.
    Gdiplus::GraphicsPath border_path;
    AddRoundedRectPath(
        border_path,
        Gdiplus::RectF(0.5f, 0.5f, static_cast<float>(width) - 1.0f,
                       static_cast<float>(height) - 1.0f),
        std::max(0.0f, window_radius - 0.5f));
    Gdiplus::Pen border_pen(
        WithAlpha(dark ? 0xFFFFFFFF : 0xFF000000, dark ? 32 : 20), 1.0f);
    g.DrawPath(&border_pen, &border_path);

    // Clip all inner content cleanly to the anti-aliased rounded container.
    g.SetClip(&window_path);

    const float h_pad = ScalePxF(static_cast<float>(kLogicalHorizontalPad));
    const float header_h = static_cast<float>(HeaderHeightPx());

    // Fixed top date bar: "x月x日  第x周  星期x" (2 spaces, no zero padding).
    SYSTEMTIME local_now{};
    ::GetLocalTime(&local_now);
    if (!visible_items_.empty() && visible_items_.front().start_utc_ms > 0) {
      UtcMsToLocalSystemTime(visible_items_.front().start_utc_ms, local_now);
    }
    std::wstring date_prefix =
        std::to_wstring(local_now.wMonth) + L"月" +
        std::to_wstring(local_now.wDay) + L"日  ";
    if (snapshot_.teaching_week == 17 || snapshot_.teaching_week == 18) {
      date_prefix += L"K" + std::to_wstring(snapshot_.teaching_week - 16) + L"  ";
    } else if (snapshot_.teaching_week > 0) {
      date_prefix +=
          L"第" + std::to_wstring(snapshot_.teaching_week) + L"周  ";
    }
    std::wstring weekday_text = FormatChineseWeekday(local_now.wDayOfWeek);

    Gdiplus::FontFamily font_family(L"Microsoft YaHei UI");
    Gdiplus::Font date_font(&font_family, ScalePxF(13.0f),
                            Gdiplus::FontStyleBold, Gdiplus::UnitPixel);
    Gdiplus::SolidBrush on_surface_brush(ArgbToGdiColor(on_surface_argb));
    Gdiplus::SolidBrush primary_brush(ArgbToGdiColor(primary_argb));

    Gdiplus::StringFormat measure_fmt(
        Gdiplus::StringFormat::GenericTypographic());
    measure_fmt.SetFormatFlags(Gdiplus::StringFormatFlagsNoWrap |
                               Gdiplus::StringFormatFlagsMeasureTrailingSpaces);
    measure_fmt.SetAlignment(Gdiplus::StringAlignmentNear);
    measure_fmt.SetLineAlignment(Gdiplus::StringAlignmentCenter);

    Gdiplus::RectF prefix_bounds;
    g.MeasureString(date_prefix.c_str(), static_cast<INT>(date_prefix.size()),
                    &date_font, Gdiplus::PointF(0.0f, 0.0f), &measure_fmt,
                    &prefix_bounds);

    Gdiplus::RectF prefix_rect(h_pad, 0.0f,
                               static_cast<float>(width) - h_pad * 2, header_h);
    g.DrawString(date_prefix.c_str(), static_cast<INT>(date_prefix.size()),
                 &date_font, prefix_rect, &measure_fmt, &on_surface_brush);

    Gdiplus::RectF weekday_rect(h_pad + prefix_bounds.Width, 0.0f,
                                static_cast<float>(width) - h_pad * 2 -
                                    prefix_bounds.Width,
                                header_h);
    g.DrawString(weekday_text.c_str(), static_cast<INT>(weekday_text.size()),
                 &date_font, weekday_rect, &measure_fmt, &primary_brush);

    // Clip scrollable list area below fixed header.
    const float bottom_pad = ScalePxF(static_cast<float>(kLogicalBottomPad));
    Gdiplus::RectF list_clip(0.0f, header_h, static_cast<float>(width),
                             static_cast<float>(height) - header_h -
                                 bottom_pad);
    g.SetClip(list_clip, Gdiplus::CombineModeIntersect);

    if (visible_items_.empty()) {
      std::wstring empty_text = snapshot_.empty_state_text.empty()
                                    ? L"今天似乎没有日程安排"
                                    : snapshot_.empty_state_text;
      Gdiplus::Font empty_font(&font_family, ScalePxF(13.0f),
                               Gdiplus::FontStyleRegular, Gdiplus::UnitPixel);
      Gdiplus::SolidBrush muted_brush(WithAlpha(on_surface_argb, 165));
      Gdiplus::StringFormat center_fmt;
      center_fmt.SetAlignment(Gdiplus::StringAlignmentCenter);
      center_fmt.SetLineAlignment(Gdiplus::StringAlignmentCenter);
      g.DrawString(empty_text.c_str(), static_cast<INT>(empty_text.size()),
                   &empty_font, list_clip, &center_fmt, &muted_brush);
    } else {
      const BYTE tint_alpha = dark ? 51 : 26;  // ~20% dark, ~10% light
      Gdiplus::SolidBrush card_brush(WithAlpha(primary_argb, tint_alpha));
      Gdiplus::SolidBrush sub_brush(WithAlpha(on_surface_argb, 178));
      Gdiplus::SolidBrush time_end_brush(WithAlpha(on_surface_argb, 165));

      Gdiplus::Font title_font(&font_family, ScalePxF(13.0f),
                               Gdiplus::FontStyleBold, Gdiplus::UnitPixel);
      Gdiplus::Font sub_font(&font_family, ScalePxF(11.5f),
                             Gdiplus::FontStyleRegular, Gdiplus::UnitPixel);
      // Use the same UI font (Microsoft YaHei UI) for times instead of Consolas.
      Gdiplus::Font time_start_font(&font_family, ScalePxF(12.5f),
                                    Gdiplus::FontStyleBold, Gdiplus::UnitPixel);
      Gdiplus::Font time_end_font(&font_family, ScalePxF(11.5f),
                                  Gdiplus::FontStyleRegular,
                                  Gdiplus::UnitPixel);

      Gdiplus::StringFormat left_fmt(
          Gdiplus::StringFormat::GenericTypographic());
      left_fmt.SetFormatFlags(Gdiplus::StringFormatFlagsNoWrap);
      left_fmt.SetTrimming(Gdiplus::StringTrimmingEllipsisCharacter);
      left_fmt.SetAlignment(Gdiplus::StringAlignmentNear);
      left_fmt.SetLineAlignment(Gdiplus::StringAlignmentCenter);

      Gdiplus::StringFormat right_fmt(
          Gdiplus::StringFormat::GenericTypographic());
      right_fmt.SetFormatFlags(Gdiplus::StringFormatFlagsNoWrap);
      right_fmt.SetAlignment(Gdiplus::StringAlignmentFar);
      right_fmt.SetLineAlignment(Gdiplus::StringAlignmentCenter);

      const float card_h = ScalePxF(static_cast<float>(kLogicalCardHeight));
      const float card_gap = ScalePxF(static_cast<float>(kLogicalCardGap));
      const float card_radius =
          ScalePxF(static_cast<float>(kLogicalCardRadius));
      const float card_w = static_cast<float>(width) - h_pad * 2.0f;
      const float inner_pad_x = ScalePxF(12.0f);
      const float inner_pad_y = ScalePxF(7.0f);
      const float time_col_w = ScalePxF(48.0f);
      const float col_gap = ScalePxF(8.0f);

      Gdiplus::GraphicsPath card_path;
      for (size_t i = 0; i < visible_items_.size(); ++i) {
        float card_y = header_h + static_cast<float>(i) * (card_h + card_gap) -
                       scroll_offset_;
        if (card_y + card_h < header_h ||
            card_y > static_cast<float>(height) - bottom_pad) {
          continue;
        }

        Gdiplus::RectF card_rect(h_pad, card_y, card_w, card_h);
        AddRoundedRectPath(card_path, card_rect, card_radius);
        g.FillPath(&card_brush, &card_path);

        const auto& item = visible_items_[i];
        float content_x = card_rect.X + inner_pad_x;
        float content_w = card_rect.Width - inner_pad_x * 2.0f;
        float left_w = std::max(10.0f, content_w - time_col_w - col_gap);
        float right_x = card_rect.X + card_rect.Width - inner_pad_x - time_col_w;

        float row_h = (card_rect.Height - inner_pad_y * 2.0f) * 0.5f;
        float row1_y = card_rect.Y + inner_pad_y;
        float row2_y = row1_y + row_h;

        std::wstring sub_line;
        if (!item.location.empty() && !item.teacher.empty()) {
          sub_line = item.location + L"  " + item.teacher;
        } else if (!item.location.empty()) {
          sub_line = item.location;
        } else {
          sub_line = item.teacher;
        }

        if (sub_line.empty()) {
          Gdiplus::RectF title_rect(content_x, card_rect.Y + inner_pad_y,
                                    left_w,
                                    card_rect.Height - inner_pad_y * 2.0f);
          g.DrawString(item.title.c_str(), static_cast<INT>(item.title.size()),
                       &title_font, title_rect, &left_fmt, &on_surface_brush);
        } else {
          Gdiplus::RectF title_rect(content_x, row1_y, left_w, row_h);
          g.DrawString(item.title.c_str(), static_cast<INT>(item.title.size()),
                       &title_font, title_rect, &left_fmt, &on_surface_brush);

          Gdiplus::RectF sub_rect(content_x, row2_y, left_w, row_h);
          g.DrawString(sub_line.c_str(), static_cast<INT>(sub_line.size()),
                       &sub_font, sub_rect, &left_fmt, &sub_brush);
        }

        if (!item.start_time_text.empty()) {
          Gdiplus::RectF start_rect(right_x, row1_y, time_col_w, row_h);
          g.DrawString(item.start_time_text.c_str(),
                       static_cast<INT>(item.start_time_text.size()),
                       &time_start_font, start_rect, &right_fmt,
                       &on_surface_brush);
        }
        if (!item.end_time_text.empty()) {
          Gdiplus::RectF end_rect(right_x, row2_y, time_col_w, row_h);
          g.DrawString(item.end_time_text.c_str(),
                       static_cast<INT>(item.end_time_text.size()),
                       &time_end_font, end_rect, &right_fmt, &time_end_brush);
        }
      }
    }

    g.Flush(Gdiplus::FlushIntentionSync);
  }

  POINT src_pt{0, 0};
  SIZE wnd_size{width, height};
  BLENDFUNCTION blend{};
  blend.BlendOp = AC_SRC_OVER;
  blend.BlendFlags = 0;
  blend.SourceConstantAlpha = 255;
  blend.AlphaFormat = AC_SRC_ALPHA;
  ::UpdateLayeredWindow(hwnd_, screen_dc, nullptr, &wnd_size, mem_dc, &src_pt,
                        0, &blend, ULW_ALPHA);

  ::SelectObject(mem_dc, old_bmp);
  ::DeleteObject(dib);
  ::DeleteDC(mem_dc);
  ::ReleaseDC(nullptr, screen_dc);
}

// static
LRESULT CALLBACK ScheduleWidgetWindow::WndProc(HWND hwnd, UINT message,
                                               WPARAM wparam,
                                               LPARAM lparam) noexcept {
  ScheduleWidgetWindow* self = nullptr;
  if (message == WM_NCCREATE) {
    auto* cs = reinterpret_cast<CREATESTRUCTW*>(lparam);
    self = static_cast<ScheduleWidgetWindow*>(cs->lpCreateParams);
    ::SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(self));
    if (self != nullptr) {
      self->hwnd_ = hwnd;
    }
  } else {
    self = reinterpret_cast<ScheduleWidgetWindow*>(
        ::GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  }

  if (self != nullptr) {
    return self->HandleMessage(hwnd, message, wparam, lparam);
  }
  return ::DefWindowProcW(hwnd, message, wparam, lparam);
}

LRESULT ScheduleWidgetWindow::HandleMessage(HWND hwnd, UINT message,
                                            WPARAM wparam,
                                            LPARAM lparam) noexcept {
  switch (message) {
    case WM_MOUSEACTIVATE:
      return MA_NOACTIVATE;

    case WM_ERASEBKGND:
      return 1;

    case WM_WINDOWPOSCHANGING: {
      auto* wp = reinterpret_cast<WINDOWPOS*>(lparam);
      if (wp != nullptr && !(wp->flags & SWP_NOZORDER)) {
        wp->hwndInsertAfter = HWND_BOTTOM;
      }
      return 0;
    }

    case WM_ACTIVATE:
      EnforceBottomZOrder();
      return 0;

    case WM_DPICHANGED: {
      UINT new_dpi = HIWORD(wparam);
      ApplyDpiAndSize(new_dpi);
      ClampToWorkArea(false);
      SaveCurrentPosition();
      InvalidateBackdropCache();
      RECT rc{};
      if (::GetClientRect(hwnd, &rc)) Paint(nullptr, rc);
      return 0;
    }

    case WM_DISPLAYCHANGE: {
      ClampToWorkArea(false);
      SaveCurrentPosition();
      InvalidateBackdropCache();
      RECT rc{};
      if (::GetClientRect(hwnd, &rc)) Paint(nullptr, rc);
      return 0;
    }

    case WM_SETCURSOR: {
      if (LOWORD(lparam) == HTCLIENT) {
        POINT pt{};
        ::GetCursorPos(&pt);
        ::ScreenToClient(hwnd, &pt);
        const ResizeCorner corner =
            (active_resize_corner_ != ResizeCorner::kNone)
                ? active_resize_corner_
                : HitTestResizeCorner(pt.x, pt.y);
        if (corner == ResizeCorner::kTopLeft ||
            corner == ResizeCorner::kBottomRight) {
          ::SetCursor(::LoadCursorW(nullptr, IDC_SIZENWSE));
          return TRUE;
        }
        if (corner == ResizeCorner::kTopRight ||
            corner == ResizeCorner::kBottomLeft) {
          ::SetCursor(::LoadCursorW(nullptr, IDC_SIZENESW));
          return TRUE;
        }
      }
      return ::DefWindowProcW(hwnd, message, wparam, lparam);
    }

    case WM_SETTINGCHANGE:
    case WM_DWMCOMPOSITIONCHANGED:
    case WM_THEMECHANGED: {
      ApplyBackdrop();
      InvalidateBackdropCache();
      RECT rc{};
      if (::GetClientRect(hwnd, &rc)) Paint(nullptr, rc);
      return 0;
    }

    case WM_TIMECHANGE: {
      RebuildVisibleItemsAndTimer();
      RECT rc{};
      if (::GetClientRect(hwnd, &rc)) Paint(nullptr, rc);
      return 0;
    }

    case WM_POWERBROADCAST:
      if (wparam == PBT_APMRESUMEAUTOMATIC || wparam == PBT_APMRESUMESUSPEND) {
        RebuildVisibleItemsAndTimer();
        InvalidateBackdropCache();
        RECT rc{};
        if (::GetClientRect(hwnd, &rc)) Paint(nullptr, rc);
      }
      return TRUE;

    case WM_TIMER:
      if (wparam == kRefreshTimerId) {
        RebuildVisibleItemsAndTimer();
        RECT rc{};
        if (::GetClientRect(hwnd, &rc)) Paint(nullptr, rc);
      } else if (wparam == kSaveTimerId) {
        ::KillTimer(hwnd, kSaveTimerId);
        SaveCurrentPosition();
      }
      return 0;

    case WM_MOUSEWHEEL:
      HandleMouseWheel(wparam);
      return 0;

    case WM_LBUTTONDOWN:
      HandleLeftButtonDown(lparam);
      return 0;

    case WM_MOUSEMOVE:
      HandleMouseMove(lparam);
      return 0;

    case WM_LBUTTONUP:
      HandleLeftButtonUp(lparam);
      return 0;

    case WM_CAPTURECHANGED: {
      const bool had_active_gesture =
          pointer_down_ &&
          (is_dragging_ || active_resize_corner_ != ResizeCorner::kNone);
      pointer_down_ = false;
      pointer_in_header_ = false;
      is_dragging_ = false;
      active_resize_corner_ = ResizeCorner::kNone;
      CancelSaveDebounce();
      if (had_active_gesture && hwnd != nullptr && ::IsWindow(hwnd)) {
        ClampToWorkArea(false);
        SaveCurrentPosition();
      }
      return 0;
    }

    case WM_EXITSIZEMOVE: {
      CancelSaveDebounce();
      ClampToWorkArea(false);
      SaveCurrentPosition();
      return 0;
    }

    case WM_QUERYENDSESSION: {
      CancelSaveDebounce();
      SaveCurrentPosition();
      return TRUE;
    }

    case WM_ENDSESSION: {
      if (wparam != 0) {
        CancelSaveDebounce();
        SaveCurrentPosition();
      }
      return 0;
    }

    case WM_PAINT: {
      // Content is pushed explicitly via UpdateLayeredWindow; never repaint
      // from WM_PAINT so OS paint invalidation cannot conflict with it.
      PAINTSTRUCT ps{};
      ::BeginPaint(hwnd, &ps);
      ::EndPaint(hwnd, &ps);
      return 0;
    }

    case WM_DESTROY: {
      CancelSaveDebounce();
      SaveCurrentPosition();
      ::KillTimer(hwnd, kRefreshTimerId);
      hwnd_ = nullptr;
      return 0;
    }

    default:
      return ::DefWindowProcW(hwnd, message, wparam, lparam);
  }
}
