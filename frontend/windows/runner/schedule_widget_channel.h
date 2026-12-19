#ifndef RUNNER_SCHEDULE_WIDGET_CHANNEL_H_
#define RUNNER_SCHEDULE_WIDGET_CHANNEL_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>

#include <memory>
#include <string>

#include "schedule_reminder_native.h"
#include "schedule_widget_window.h"

// Bridges com.grademonitor.app/schedule_widget MethodChannel calls to the
// native Windows desktop timetable widget window.
class ScheduleWidgetChannel {
 public:
  ScheduleWidgetChannel();
  ~ScheduleWidgetChannel();

  ScheduleWidgetChannel(const ScheduleWidgetChannel&) = delete;
  ScheduleWidgetChannel& operator=(const ScheduleWidgetChannel&) = delete;

  void Initialize(flutter::BinaryMessenger* messenger, HWND main_hwnd);
  void Shutdown();
  void SetInitialDeepLink(const std::string& deep_link);

 private:
  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  void HandleScheduleNativeReminders(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  void HandleShowSystemNotification(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  void EmitDeepLink(const ScheduleReminderDeepLink& link);
  void EmitDeepLinkValue(const flutter::EncodableValue& value);

  bool LoadConfigEnabled() const;
  void SaveConfigEnabled(bool enabled) const;
  bool LoadSnapshotFromDisk(ScheduleWidgetSnapshot& out_snapshot) const;
  void SaveSnapshotJsonToDisk(const std::string& json_utf8) const;
  void DeleteSnapshotFromDisk() const;

  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  std::unique_ptr<ScheduleWidgetWindow> widget_window_;
  std::unique_ptr<ScheduleReminderNative> reminder_native_;
  HWND main_hwnd_ = nullptr;
  bool enabled_ = false;
  // A Map for the Dart deep link handler; null when nothing is pending. The
  // previous String form was silently dropped by Dart, which only accepts a
  // Map, so both forms are normalized before they are stored here.
  flutter::EncodableValue pending_deep_link_;
};

#endif  // RUNNER_SCHEDULE_WIDGET_CHANNEL_H_
