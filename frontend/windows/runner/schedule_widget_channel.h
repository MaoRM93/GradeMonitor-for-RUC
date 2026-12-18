#ifndef RUNNER_SCHEDULE_WIDGET_CHANNEL_H_
#define RUNNER_SCHEDULE_WIDGET_CHANNEL_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>

#include <memory>
#include <string>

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

  bool LoadConfigEnabled() const;
  void SaveConfigEnabled(bool enabled) const;
  bool LoadSnapshotFromDisk(ScheduleWidgetSnapshot& out_snapshot) const;
  void SaveSnapshotJsonToDisk(const std::string& json_utf8) const;
  void DeleteSnapshotFromDisk() const;

  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  std::unique_ptr<ScheduleWidgetWindow> widget_window_;
  HWND main_hwnd_ = nullptr;
  bool enabled_ = false;
  std::string pending_deep_link_;
};

#endif  // RUNNER_SCHEDULE_WIDGET_CHANNEL_H_
