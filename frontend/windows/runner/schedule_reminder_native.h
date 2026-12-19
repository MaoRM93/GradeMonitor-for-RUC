#ifndef RUNNER_SCHEDULE_REMINDER_NATIVE_H_
#define RUNNER_SCHEDULE_REMINDER_NATIVE_H_

#include <windows.h>

#include <condition_variable>
#include <cstdint>
#include <functional>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

// One scheduled reminder handed over by the Dart layer through the
// "com.grademonitor.app/schedule_widget" MethodChannel.
struct ScheduleReminder {
  std::string id;
  std::string instance_id;
  std::string title;
  std::string body;
  std::string route;
  std::string event_id;
  std::string date_iso;
  std::string payload;
  int64_t trigger_utc_ms = 0;
};

// Structured request produced when the user clicks a reminder balloon. The
// Dart layer only accepts a Map on "onDeepLink", so the assembled
// grademonitor:// link is forwarded together with the fields it reads.
struct ScheduleReminderDeepLink {
  std::string deep_link;
  std::string route;
  std::string id;
  std::string date_iso;
  std::string payload;
};

// Pure Win32 scheduled reminder delivery.
//
// The pending reminder list is persisted to
// %APPDATA%\GradeMonitor\schedule_reminders.json and delivered as a tray
// balloon notification. A single background worker waits on a
// condition_variable until the nearest trigger time (never longer than 60
// seconds, so system clock changes and sleep/resume are recovered), so there
// is no per-second polling. All notification clicks are handled on the thread
// that created the hidden tray window (the Flutter platform thread).
class ScheduleReminderNative {
 public:
  using DeepLinkCallback =
      std::function<void(const ScheduleReminderDeepLink& link)>;

  ScheduleReminderNative();
  ~ScheduleReminderNative();

  ScheduleReminderNative(const ScheduleReminderNative&) = delete;
  ScheduleReminderNative& operator=(const ScheduleReminderNative&) = delete;

  void SetMainWindow(HWND main_hwnd);
  void SetDeepLinkCallback(DeepLinkCallback callback);

  // Creates the hidden tray window, reloads persisted reminders and starts
  // the worker thread. Must be called on the Flutter platform thread.
  void Start();
  // Stops and joins the worker thread and removes the tray icon. Must be
  // called on the same thread as Start().
  void Shutdown();

  // Replaces the whole pending set (past entries dropped, at most 48 kept,
  // nearest first) and persists it.
  bool ScheduleReminders(const std::vector<ScheduleReminder>& reminders);
  // Clears memory and disk state and stops the countdown.
  void CancelAll();
  // Shows one tray balloon immediately; nothing is persisted. Returns false
  // when the balloon could not be handed to the shell, so that the Dart layer
  // can fall back to its own notification path.
  bool ShowSystemNotification(const std::string& title,
                              const std::string& body,
                              const std::string& payload);

 private:
  // Identifies the reminder a visible balloon belongs to, so that a click can
  // be turned back into the deep link the Dart layer understands.
  struct BalloonRecord {
    std::string payload;
    std::string route;
    std::string instance_id;
    std::string date_iso;
  };

  // Heap payload used to move a balloon request onto the tray window thread.
  struct BalloonPayload {
    std::wstring title;
    std::wstring body;
    BalloonRecord record;
  };

  static LRESULT CALLBACK TrayWndProc(HWND hwnd, UINT message, WPARAM wparam,
                                      LPARAM lparam) noexcept;
  LRESULT HandleTrayMessage(HWND hwnd, UINT message, WPARAM wparam,
                            LPARAM lparam) noexcept;

  void CreateTrayWindow();
  bool EnsureTrayIcon();
  void RemoveTrayIcon();
  bool ShowBalloon(const std::wstring& title, const std::wstring& body,
                   const BalloonRecord& record);
  bool ShowBalloonNow(const std::wstring& title, const std::wstring& body,
                      const BalloonRecord& record);
  void HandleBalloonClick();
  // Returns false when the balloon could not be shown, so that the caller can
  // keep the reminder instead of dropping it.
  bool DeliverReminder(const ScheduleReminder& reminder);
  void FocusMainWindow() const;
  std::string BuildDeepLink(const BalloonRecord& record) const;
  void DispatchDeepLink(const BalloonRecord& record);

  void WorkerMain();
  void WakeWorker();
  void LoadFromDiskLocked();
  void SaveToDiskLocked() const;

  mutable std::mutex mutex_;
  std::condition_variable cv_;
  std::vector<ScheduleReminder> reminders_;
  // Bumped whenever the pending set changes, so the worker can tell whether
  // the wake-up it may have missed arrived while it was delivering balloons.
  uint64_t wake_generation_ = 0;
  // Earliest time the worker may retry a reminder whose balloon could not be
  // shown (for example while the shell is restarting).
  int64_t retry_not_before_utc_ms_ = 0;
  // Earliest time the next balloon may be shown. The shell keeps one balloon
  // per icon, so back-to-back reminders are spaced out instead of replacing
  // the balloon that is currently on screen.
  int64_t next_delivery_utc_ms_ = 0;
  bool stop_requested_ = false;
  bool started_ = false;
  std::thread worker_;

  // %APPDATA%\GradeMonitor, resolved once in Start() on the platform thread.
  std::wstring app_data_dir_;
  HWND main_hwnd_ = nullptr;
  HWND tray_hwnd_ = nullptr;
  DWORD tray_thread_id_ = 0;
  bool tray_icon_added_ = false;
  UINT taskbar_created_message_ = 0;

  BalloonRecord balloon_;
  DeepLinkCallback deep_link_callback_;
};

#endif  // RUNNER_SCHEDULE_REMINDER_NATIVE_H_
