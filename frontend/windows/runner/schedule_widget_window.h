#ifndef RUNNER_SCHEDULE_WIDGET_WINDOW_H_
#define RUNNER_SCHEDULE_WIDGET_WINDOW_H_

#include <windows.h>

#include <cstdint>
#include <functional>
#include <string>
#include <vector>

struct ScheduleWidgetItem {
  std::wstring title;
  std::wstring location;
  std::wstring teacher;
  std::wstring start_time_text;
  std::wstring end_time_text;
  int64_t start_utc_ms = 0;
  int64_t end_utc_ms = 0;
};

struct ScheduleWidgetTheme {
  std::string mode = "system";  // "system", "light", "dark"
  uint32_t light_surface = 0xFFFFFFFF;
  uint32_t light_on_surface = 0xFF1A1C1E;
  uint32_t light_primary = 0xFF6750A4;
  uint32_t dark_surface = 0xFF1E1E22;
  uint32_t dark_on_surface = 0xFFE6E1E5;
  uint32_t dark_primary = 0xFFD0BCFF;
};

struct ScheduleWidgetSnapshot {
  int teaching_week = 0;
  std::wstring empty_state_text = L"点击登录";
  ScheduleWidgetTheme theme;
  std::vector<ScheduleWidgetItem> items;
};

// Native Win32 borderless desktop timetable widget window.
class ScheduleWidgetWindow {
 public:
  using DeepLinkCallback = std::function<void(const std::string& deep_link)>;

  ScheduleWidgetWindow();
  ~ScheduleWidgetWindow();

  ScheduleWidgetWindow(const ScheduleWidgetWindow&) = delete;
  ScheduleWidgetWindow& operator=(const ScheduleWidgetWindow&) = delete;

  void SetDeepLinkCallback(DeepLinkCallback callback);
  void SetMainWindow(HWND main_hwnd);

  bool CreateAndShow();
  void Destroy();
  bool IsVisible() const;

  void UpdateSnapshot(const ScheduleWidgetSnapshot& snapshot);
  void ClearSnapshot();

 private:
  static LRESULT CALLBACK WndProc(HWND hwnd, UINT message, WPARAM wparam,
                                  LPARAM lparam) noexcept;
  LRESULT HandleMessage(HWND hwnd, UINT message, WPARAM wparam,
                        LPARAM lparam) noexcept;

  bool RegisterWindowClass();
  void ApplyRoundedCorners();
  void ApplyBackdrop();
  bool EnsureBackdropCache(int width, int height, uint32_t surface_argb);
  void InvalidateBackdropCache();
  void ApplyDpiAndSize(UINT dpi);
  void ClampToWorkArea(bool save_position);
  void LoadSavedState(int& out_x, int& out_y, bool& out_has_pos,
                      UINT& out_dpi, float& out_scale) const;
  void SavePosition(int x, int y);
  void SaveCurrentPosition();
  void ScheduleSaveDebounce();
  void CancelSaveDebounce();

  enum class ResizeCorner {
    kNone,
    kTopLeft,
    kTopRight,
    kBottomLeft,
    kBottomRight,
  };
  ResizeCorner HitTestResizeCorner(int x, int y) const;

  void EnforceBottomZOrder();
  HWND TryFindDesktopWorkerW() const;

  void RebuildVisibleItemsAndTimer();
  void ScheduleNextRefreshTimer(int64_t now_utc_ms);
  bool IsDarkThemeActive() const;

  void HandleMouseWheel(WPARAM wparam);
  void HandleLeftButtonDown(LPARAM lparam);
  void HandleMouseMove(LPARAM lparam);
  void HandleLeftButtonUp(LPARAM lparam);
  void TriggerDeepLink();

  void Paint(HDC hdc, const RECT& client_rect);
  int HeaderHeightPx() const;
  int ScalePx(int logical_px) const;
  float ScalePxF(float logical_px) const;

  HWND hwnd_ = nullptr;
  HWND main_hwnd_ = nullptr;
  UINT dpi_ = 96;
  float user_scale_ = 1.0f;
  bool backdrop_enabled_ = false;
  bool capture_exclusion_ready_ = false;

  bool backdrop_cache_valid_ = false;
  int backdrop_cache_width_ = 0;
  int backdrop_cache_height_ = 0;
  uint32_t backdrop_cache_surface_ = 0;
  BYTE backdrop_cache_tint_ = 0;
  RECT backdrop_cache_rect_{};
  std::vector<uint32_t> backdrop_pixels_;

  bool has_last_saved_state_ = false;
  int last_saved_x_ = 0;
  int last_saved_y_ = 0;
  UINT last_saved_dpi_ = 0;
  int last_saved_scale_pct_ = 0;

  ScheduleWidgetSnapshot snapshot_;
  std::vector<ScheduleWidgetItem> visible_items_;

  float scroll_offset_ = 0.0f;
  float max_scroll_offset_ = 0.0f;

  bool pointer_down_ = false;
  bool pointer_in_header_ = false;
  bool is_dragging_ = false;
  ResizeCorner active_resize_corner_ = ResizeCorner::kNone;
  float resize_start_scale_ = 1.0f;
  POINT drag_start_cursor_{};
  RECT drag_start_window_{};

  DeepLinkCallback deep_link_callback_;
  ULONG_PTR gdiplus_token_ = 0;
  bool gdiplus_initialized_ = false;
};

#endif  // RUNNER_SCHEDULE_WIDGET_WINDOW_H_
