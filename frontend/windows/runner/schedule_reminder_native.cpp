#include "schedule_reminder_native.h"

#include <shellapi.h>
#include <shlobj.h>

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <fstream>
#include <limits>
#include <new>
#include <sstream>
#include <utility>

#include "resource.h"

namespace {

constexpr wchar_t kTrayWindowClass[] =
    L"GradeMonitorScheduleReminderTrayWindow";
// The tooltip is built from UTF-8 bytes at runtime so that the source file
// stays pure ASCII and cannot be misread through the ANSI code page.
constexpr char kTrayTooltipUtf8[] =
    "GradeMonitor \xe6\x97\xa5\xe7\xa8\x8b\xe6\x8f\x90\xe9\x86\x92";
constexpr wchar_t kRemindersFileName[] = L"\\schedule_reminders.json";
constexpr UINT kTrayIconId = 1;
constexpr UINT kTrayCallbackMessage = WM_APP + 0x51;
constexpr UINT kBalloonRequestMessage = WM_APP + 0x52;
// The temporary tray icon only exists so that a balloon can be shown, so it is
// torn down again shortly after the balloon expires. The timer is restarted by
// every new balloon, which keeps the icon alive while one is still on screen.
constexpr UINT_PTR kBalloonDismissTimerId = 1;
// Long enough that a user who reads the reminder a minute or two later can
// still click it (the click is the only way back to the deep link), short
// enough that the temporary icon does not sit next to the tray icon that the
// Dart tray plugin owns for the rest of the session.
constexpr UINT kBalloonDismissDelayMs = 120000;
constexpr size_t kMaxReminders = 48;
constexpr int64_t kMaxWaitMs = 60LL * 1000LL;
constexpr int64_t kDueToleranceMs = 1000;
// A balloon that could not be shown (the shell is restarting, for example) is
// retried after this delay instead of being dropped.
constexpr int64_t kRetryDelayMs = 30LL * 1000LL;
// The shell shows a single balloon per icon, so reminders that fall due at the
// same moment are spaced out instead of overwriting each other.
constexpr int64_t kBalloonSpacingMs = 10LL * 1000LL;

int64_t NowUtcMs() {
  FILETIME ft{};
  ::GetSystemTimeAsFileTime(&ft);
  ULARGE_INTEGER uli{};
  uli.LowPart = ft.dwLowDateTime;
  uli.HighPart = ft.dwHighDateTime;
  constexpr uint64_t kEpochDiff100Ns = 116444736000000000ULL;
  if (uli.QuadPart < kEpochDiff100Ns) return 0;
  return static_cast<int64_t>((uli.QuadPart - kEpochDiff100Ns) / 10000ULL);
}

std::wstring GetAppDataGradeMonitorDir() {
  PWSTR raw_path = nullptr;
  if (FAILED(::SHGetKnownFolderPath(FOLDERID_RoamingAppData, 0, nullptr,
                                    &raw_path)) ||
      raw_path == nullptr) {
    return std::wstring();
  }
  std::wstring dir(raw_path);
  ::CoTaskMemFree(raw_path);
  if (!dir.empty() && dir.back() != L'\\') {
    dir.push_back(L'\\');
  }
  dir += L"GradeMonitor";
  return dir;
}

void EnsureDirectoryExists(const std::wstring& dir) {
  if (dir.empty()) return;
  ::SHCreateDirectoryExW(nullptr, dir.c_str(), nullptr);
}

std::wstring RemindersFilePath(const std::wstring& dir) {
  if (dir.empty()) return std::wstring();
  return dir + kRemindersFileName;
}

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) return std::wstring();
  const int needed = ::MultiByteToWideChar(
      CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), nullptr, 0);
  if (needed <= 0) return std::wstring();
  std::wstring out(static_cast<size_t>(needed), L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                        out.data(), needed);
  return out;
}

HICON LoadTrayIcon() {
  HICON icon = static_cast<HICON>(::LoadImageW(
      ::GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON,
      0, 0, LR_DEFAULTSIZE | LR_SHARED));
  if (icon == nullptr) {
    icon = ::LoadIconW(nullptr, IDI_APPLICATION);
  }
  return icon;
}

void AppendJsonEscaped(std::string& out, const std::string& value) {
  out.push_back('"');
  for (const char c : value) {
    const unsigned char raw = static_cast<unsigned char>(c);
    switch (c) {
      case '"':
        out += "\\\"";
        break;
      case '\\':
        out += "\\\\";
        break;
      case '\b':
        out += "\\b";
        break;
      case '\f':
        out += "\\f";
        break;
      case '\n':
        out += "\\n";
        break;
      case '\r':
        out += "\\r";
        break;
      case '\t':
        out += "\\t";
        break;
      default:
        if (raw < 0x20) {
          char buffer[8] = {};
          std::snprintf(buffer, sizeof(buffer), "\\u%04x",
                        static_cast<unsigned int>(raw));
          out += buffer;
        } else {
          out.push_back(c);
        }
        break;
    }
  }
  out.push_back('"');
}

void SkipJsonWs(const std::string& src, size_t& pos) {
  while (pos < src.size() && (src[pos] == ' ' || src[pos] == '\t' ||
                              src[pos] == '\r' || src[pos] == '\n')) {
    ++pos;
  }
}

void AppendUtf8CodePoint(std::string& out, uint32_t code_point) {
  if (code_point <= 0x7F) {
    out.push_back(static_cast<char>(code_point));
  } else if (code_point <= 0x7FF) {
    out.push_back(static_cast<char>(0xC0 | ((code_point >> 6) & 0x1F)));
    out.push_back(static_cast<char>(0x80 | (code_point & 0x3F)));
  } else if (code_point <= 0xFFFF) {
    out.push_back(static_cast<char>(0xE0 | ((code_point >> 12) & 0x0F)));
    out.push_back(static_cast<char>(0x80 | ((code_point >> 6) & 0x3F)));
    out.push_back(static_cast<char>(0x80 | (code_point & 0x3F)));
  } else if (code_point <= 0x10FFFF) {
    out.push_back(static_cast<char>(0xF0 | ((code_point >> 18) & 0x07)));
    out.push_back(static_cast<char>(0x80 | ((code_point >> 12) & 0x3F)));
    out.push_back(static_cast<char>(0x80 | ((code_point >> 6) & 0x3F)));
    out.push_back(static_cast<char>(0x80 | (code_point & 0x3F)));
  }
}

bool ParseJsonHex4(const std::string& src, size_t& pos, uint32_t& out) {
  if (pos + 4 > src.size()) return false;
  uint32_t value = 0;
  for (int i = 0; i < 4; ++i) {
    const char c = src[pos + static_cast<size_t>(i)];
    uint32_t digit = 0;
    if (c >= '0' && c <= '9') {
      digit = static_cast<uint32_t>(c - '0');
    } else if (c >= 'a' && c <= 'f') {
      digit = static_cast<uint32_t>(c - 'a') + 10U;
    } else if (c >= 'A' && c <= 'F') {
      digit = static_cast<uint32_t>(c - 'A') + 10U;
    } else {
      return false;
    }
    value = (value << 4) | digit;
  }
  pos += 4;
  out = value;
  return true;
}

bool ParseJsonString(const std::string& src, size_t& pos, std::string& out) {
  out.clear();
  if (pos >= src.size() || src[pos] != '"') return false;
  ++pos;
  while (pos < src.size()) {
    const char c = src[pos++];
    if (c == '"') return true;
    if (c != '\\') {
      out.push_back(c);
      continue;
    }
    if (pos >= src.size()) return false;
    const char esc = src[pos++];
    switch (esc) {
      case '"':
        out.push_back('"');
        break;
      case '\\':
        out.push_back('\\');
        break;
      case '/':
        out.push_back('/');
        break;
      case 'b':
        out.push_back('\b');
        break;
      case 'f':
        out.push_back('\f');
        break;
      case 'n':
        out.push_back('\n');
        break;
      case 'r':
        out.push_back('\r');
        break;
      case 't':
        out.push_back('\t');
        break;
      case 'u': {
        uint32_t code_point = 0;
        if (!ParseJsonHex4(src, pos, code_point)) return false;
        if (code_point >= 0xD800 && code_point <= 0xDBFF &&
            pos + 1 < src.size() && src[pos] == '\\' && src[pos + 1] == 'u') {
          const size_t saved = pos;
          pos += 2;
          uint32_t low = 0;
          if (ParseJsonHex4(src, pos, low) && low >= 0xDC00 &&
              low <= 0xDFFF) {
            code_point =
                0x10000 + ((code_point - 0xD800) << 10) + (low - 0xDC00);
          } else {
            pos = saved;
          }
        }
        AppendUtf8CodePoint(out, code_point);
        break;
      }
      default:
        return false;
    }
  }
  return false;
}

bool SkipJsonValue(const std::string& src, size_t& pos) {
  SkipJsonWs(src, pos);
  if (pos >= src.size()) return false;
  const char c = src[pos];
  if (c == '"') {
    std::string ignored;
    return ParseJsonString(src, pos, ignored);
  }
  if (c == '{' || c == '[') {
    const bool is_object = (c == '{');
    const char close = is_object ? '}' : ']';
    ++pos;
    SkipJsonWs(src, pos);
    if (pos < src.size() && src[pos] == close) {
      ++pos;
      return true;
    }
    while (pos < src.size()) {
      SkipJsonWs(src, pos);
      if (is_object) {
        std::string key;
        if (!ParseJsonString(src, pos, key)) return false;
        SkipJsonWs(src, pos);
        if (pos >= src.size() || src[pos] != ':') return false;
        ++pos;
      }
      if (!SkipJsonValue(src, pos)) return false;
      SkipJsonWs(src, pos);
      if (pos >= src.size()) return false;
      if (src[pos] == ',') {
        ++pos;
        continue;
      }
      if (src[pos] == close) {
        ++pos;
        return true;
      }
      return false;
    }
    return false;
  }
  const size_t start = pos;
  while (pos < src.size() && src[pos] != ',' && src[pos] != '}' &&
         src[pos] != ']' && src[pos] != ' ' && src[pos] != '\t' &&
         src[pos] != '\r' && src[pos] != '\n') {
    ++pos;
  }
  return pos > start;
}

bool ParseJsonInt64(const std::string& src, size_t& pos, int64_t& out) {
  SkipJsonWs(src, pos);
  const size_t start = pos;
  bool negative = false;
  if (pos < src.size() && (src[pos] == '-' || src[pos] == '+')) {
    negative = (src[pos] == '-');
    ++pos;
  }
  const size_t digit_start = pos;
  while (pos < src.size() && src[pos] >= '0' && src[pos] <= '9') {
    ++pos;
  }
  if (pos == digit_start) {
    pos = start;
    return false;
  }
  int64_t value = 0;
  for (size_t i = digit_start; i < pos; ++i) {
    const int digit = src[i] - '0';
    if (value > (std::numeric_limits<int64_t>::max() - digit) / 10) {
      value = std::numeric_limits<int64_t>::max();
      break;
    }
    value = value * 10 + digit;
  }
  while (pos < src.size() &&
         (src[pos] == '.' || src[pos] == 'e' || src[pos] == 'E' ||
          src[pos] == '+' || src[pos] == '-' ||
          (src[pos] >= '0' && src[pos] <= '9'))) {
    ++pos;
  }
  out = negative ? -value : value;
  return true;
}

bool ParseReminderObject(const std::string& src, size_t& pos,
                         ScheduleReminder& out) {
  SkipJsonWs(src, pos);
  if (pos >= src.size() || src[pos] != '{') return false;
  ++pos;
  SkipJsonWs(src, pos);
  if (pos < src.size() && src[pos] == '}') {
    ++pos;
    return true;
  }
  while (pos < src.size()) {
    SkipJsonWs(src, pos);
    std::string key;
    if (!ParseJsonString(src, pos, key)) return false;
    SkipJsonWs(src, pos);
    if (pos >= src.size() || src[pos] != ':') return false;
    ++pos;
    bool ok = true;
    if (key == "id") {
      ok = ParseJsonString(src, pos, out.id);
    } else if (key == "instanceId") {
      ok = ParseJsonString(src, pos, out.instance_id);
    } else if (key == "title") {
      ok = ParseJsonString(src, pos, out.title);
    } else if (key == "body") {
      ok = ParseJsonString(src, pos, out.body);
    } else if (key == "route") {
      ok = ParseJsonString(src, pos, out.route);
    } else if (key == "eventId") {
      ok = ParseJsonString(src, pos, out.event_id);
    } else if (key == "dateIso") {
      ok = ParseJsonString(src, pos, out.date_iso);
    } else if (key == "payload") {
      ok = ParseJsonString(src, pos, out.payload);
    } else if (key == "triggerAtUtcMs") {
      ok = ParseJsonInt64(src, pos, out.trigger_utc_ms);
    } else {
      ok = SkipJsonValue(src, pos);
    }
    if (!ok) return false;
    SkipJsonWs(src, pos);
    if (pos >= src.size()) return false;
    if (src[pos] == ',') {
      ++pos;
      continue;
    }
    if (src[pos] == '}') {
      ++pos;
      return true;
    }
    return false;
  }
  return false;
}

bool ParseRemindersJson(const std::string& src,
                        std::vector<ScheduleReminder>& out) {
  size_t pos = 0;
  SkipJsonWs(src, pos);
  if (pos >= src.size() || src[pos] != '{') return false;
  ++pos;
  SkipJsonWs(src, pos);
  if (pos < src.size() && src[pos] == '}') return false;
  while (pos < src.size()) {
    SkipJsonWs(src, pos);
    std::string key;
    if (!ParseJsonString(src, pos, key)) return false;
    SkipJsonWs(src, pos);
    if (pos >= src.size() || src[pos] != ':') return false;
    ++pos;
    SkipJsonWs(src, pos);
    if (key == "reminders") {
      if (pos >= src.size() || src[pos] != '[') return false;
      ++pos;
      SkipJsonWs(src, pos);
      if (pos < src.size() && src[pos] == ']') {
        ++pos;
      } else {
        while (pos < src.size()) {
          ScheduleReminder reminder;
          if (!ParseReminderObject(src, pos, reminder)) return false;
          out.push_back(reminder);
          SkipJsonWs(src, pos);
          if (pos >= src.size()) return false;
          if (src[pos] == ',') {
            ++pos;
            continue;
          }
          if (src[pos] == ']') {
            ++pos;
            break;
          }
          return false;
        }
      }
    } else if (!SkipJsonValue(src, pos)) {
      return false;
    }
    SkipJsonWs(src, pos);
    if (pos >= src.size()) return false;
    if (src[pos] == ',') {
      ++pos;
      continue;
    }
    if (src[pos] == '}') {
      ++pos;
      break;
    }
    return false;
  }
  return true;
}

std::string UrlEncode(const std::string& value) {
  static const char kHex[] = "0123456789ABCDEF";
  std::string out;
  out.reserve(value.size());
  for (const char c : value) {
    const unsigned char raw = static_cast<unsigned char>(c);
    const bool unreserved = (raw >= 'A' && raw <= 'Z') ||
                            (raw >= 'a' && raw <= 'z') ||
                            (raw >= '0' && raw <= '9') || raw == '-' ||
                            raw == '_' || raw == '.' || raw == '~';
    if (unreserved) {
      out.push_back(c);
    } else {
      out.push_back('%');
      out.push_back(kHex[(raw >> 4) & 0x0F]);
      out.push_back(kHex[raw & 0x0F]);
    }
  }
  return out;
}

std::string DecodeUrlComponent(const std::string& value) {
  std::string out;
  out.reserve(value.size());
  for (size_t i = 0; i < value.size(); ++i) {
    const char c = value[i];
    if (c == '%' && i + 2 < value.size()) {
      const auto hex_digit = [](char ch) -> int {
        if (ch >= '0' && ch <= '9') return ch - '0';
        if (ch >= 'a' && ch <= 'f') return ch - 'a' + 10;
        if (ch >= 'A' && ch <= 'F') return ch - 'A' + 10;
        return -1;
      };
      const int high = hex_digit(value[i + 1]);
      const int low = hex_digit(value[i + 2]);
      if (high >= 0 && low >= 0) {
        out.push_back(static_cast<char>((high << 4) | low));
        i += 2;
        continue;
      }
    }
    out.push_back(c == '+' ? ' ' : c);
  }
  return out;
}

// Reads the "route" query parameter of a grademonitor:// payload. A payload
// such as "grademonitor://auth?route=reauth" must not reach Dart as a plain
// timetable deep link, so the route it carries is forwarded separately.
std::string ExtractDeepLinkRoute(const std::string& payload) {
  const std::string prefix = "grademonitor://";
  if (payload.compare(0, prefix.size(), prefix) != 0) return std::string();
  const size_t query = payload.find('?');
  if (query == std::string::npos) return std::string();
  size_t pos = query + 1;
  while (pos < payload.size()) {
    const size_t amp = payload.find('&', pos);
    const size_t end = (amp == std::string::npos) ? payload.size() : amp;
    const std::string pair = payload.substr(pos, end - pos);
    const size_t eq = pair.find('=');
    if (eq != std::string::npos && pair.compare(0, eq, "route") == 0) {
      return DecodeUrlComponent(pair.substr(eq + 1));
    }
    if (amp == std::string::npos) break;
    pos = amp + 1;
  }
  return std::string();
}

}  // namespace

ScheduleReminderNative::ScheduleReminderNative() = default;

ScheduleReminderNative::~ScheduleReminderNative() { Shutdown(); }

void ScheduleReminderNative::SetMainWindow(HWND main_hwnd) {
  main_hwnd_ = main_hwnd;
}

void ScheduleReminderNative::SetDeepLinkCallback(DeepLinkCallback callback) {
  deep_link_callback_ = std::move(callback);
}

void ScheduleReminderNative::Start() {
  if (started_) return;
  started_ = true;
  // Resolve the shell folder once, on the platform thread, so that the worker
  // thread never calls shell APIs (SHGetKnownFolderPath expects COM).
  app_data_dir_ = GetAppDataGradeMonitorDir();
  EnsureDirectoryExists(app_data_dir_);
  CreateTrayWindow();
  {
    std::lock_guard<std::mutex> lock(mutex_);
    stop_requested_ = false;
    LoadFromDiskLocked();
  }
  worker_ = std::thread(&ScheduleReminderNative::WorkerMain, this);
}

void ScheduleReminderNative::Shutdown() {
  if (!started_) return;
  started_ = false;
  {
    std::lock_guard<std::mutex> lock(mutex_);
    stop_requested_ = true;
  }
  WakeWorker();
  if (worker_.joinable()) {
    worker_.join();
  }
  RemoveTrayIcon();
  if (tray_hwnd_ != nullptr) {
    // Balloon requests that were posted but never dispatched still own a heap
    // payload; drain them before the window and its message queue go away.
    MSG pending{};
    while (::PeekMessageW(&pending, tray_hwnd_, kBalloonRequestMessage,
                          kBalloonRequestMessage, PM_REMOVE) != FALSE) {
      delete reinterpret_cast<BalloonPayload*>(pending.lParam);
    }
    ::DestroyWindow(tray_hwnd_);
    tray_hwnd_ = nullptr;
  }
  tray_thread_id_ = 0;
}

bool ScheduleReminderNative::ScheduleReminders(
    const std::vector<ScheduleReminder>& reminders) {
  const int64_t now = NowUtcMs();
  std::vector<ScheduleReminder> filtered;
  filtered.reserve(reminders.size());
  for (const ScheduleReminder& item : reminders) {
    if (item.trigger_utc_ms <= now) continue;
    ScheduleReminder copy = item;
    if (copy.id.empty()) copy.id = copy.instance_id;
    if (copy.id.empty()) copy.id = std::to_string(copy.trigger_utc_ms);
    filtered.push_back(copy);
  }
  std::sort(filtered.begin(), filtered.end(),
            [](const ScheduleReminder& a, const ScheduleReminder& b) {
              if (a.trigger_utc_ms != b.trigger_utc_ms) {
                return a.trigger_utc_ms < b.trigger_utc_ms;
              }
              return a.id < b.id;
            });
  std::vector<ScheduleReminder> kept;
  kept.reserve(kMaxReminders);
  for (const ScheduleReminder& item : filtered) {
    bool duplicate = false;
    for (const ScheduleReminder& existing : kept) {
      if (existing.id == item.id) {
        duplicate = true;
        break;
      }
    }
    if (duplicate) continue;
    kept.push_back(item);
    if (kept.size() >= kMaxReminders) break;
  }
  {
    std::lock_guard<std::mutex> lock(mutex_);
    reminders_.swap(kept);
    retry_not_before_utc_ms_ = 0;
    next_delivery_utc_ms_ = 0;
    ++wake_generation_;
    SaveToDiskLocked();
  }
  WakeWorker();
  return true;
}

void ScheduleReminderNative::CancelAll() {
  {
    std::lock_guard<std::mutex> lock(mutex_);
    reminders_.clear();
    retry_not_before_utc_ms_ = 0;
    next_delivery_utc_ms_ = 0;
    ++wake_generation_;
    SaveToDiskLocked();
  }
  WakeWorker();
}

bool ScheduleReminderNative::ShowSystemNotification(
    const std::string& title, const std::string& body,
    const std::string& payload) {
  BalloonRecord record;
  record.payload = payload;
  return ShowBalloon(Utf8ToWide(title), Utf8ToWide(body), record);
}

void ScheduleReminderNative::WakeWorker() { cv_.notify_all(); }

void ScheduleReminderNative::WorkerMain() {
  std::unique_lock<std::mutex> lock(mutex_);
  while (!stop_requested_) {
    const uint64_t generation = wake_generation_;
    const int64_t now = NowUtcMs();
    // While a failed delivery is backing off, overdue reminders stay in the
    // set but are not picked up, so a shell that refuses balloons cannot turn
    // the worker into a busy loop.
    // The same gate spaces consecutive balloons: the shell replaces the
    // balloon of an icon instead of stacking them, so reminders that fall due
    // together would silently swallow each other.
    const int64_t gate_ms =
        (std::max)(retry_not_before_utc_ms_, next_delivery_utc_ms_);
    const bool delivery_allowed = now >= gate_ms;
    std::vector<ScheduleReminder> due;
    int64_t nearest = 0;
    bool has_pending = false;
    for (auto it = reminders_.begin(); it != reminders_.end();) {
      if (delivery_allowed && it->trigger_utc_ms <= now + kDueToleranceMs) {
        due.push_back(*it);
        it = reminders_.erase(it);
      } else {
        int64_t next_ms = it->trigger_utc_ms;
        if (next_ms <= now) next_ms = gate_ms;
        if (!has_pending || next_ms < nearest) {
          nearest = next_ms;
          has_pending = true;
        }
        ++it;
      }
    }
    if (!due.empty()) {
      std::sort(due.begin(), due.end(),
                [](const ScheduleReminder& a, const ScheduleReminder& b) {
                  return a.trigger_utc_ms < b.trigger_utc_ms;
                });
      // Only the first one is shown now; the rest go back and are spaced out
      // by kBalloonSpacingMs.
      if (due.size() > 1) {
        reminders_.insert(reminders_.end(), due.begin() + 1, due.end());
        std::sort(reminders_.begin(), reminders_.end(),
                  [](const ScheduleReminder& a, const ScheduleReminder& b) {
                    return a.trigger_utc_ms < b.trigger_utc_ms;
                  });
        due.resize(1);
      }
      next_delivery_utc_ms_ = NowUtcMs() + kBalloonSpacingMs;
      SaveToDiskLocked();
    }
    lock.unlock();
    std::vector<ScheduleReminder> failed;
    for (const ScheduleReminder& item : due) {
      if (!DeliverReminder(item)) failed.push_back(item);
    }
    lock.lock();
    if (!failed.empty()) {
      // The balloon could not be shown at all. Put the reminders back, wait
      // out the back-off window and recompute the next wake-up.
      reminders_.insert(reminders_.end(), failed.begin(), failed.end());
      std::sort(reminders_.begin(), reminders_.end(),
                [](const ScheduleReminder& a, const ScheduleReminder& b) {
                  return a.trigger_utc_ms < b.trigger_utc_ms;
                });
      retry_not_before_utc_ms_ = NowUtcMs() + kRetryDelayMs;
      SaveToDiskLocked();
      continue;
    }
    if (stop_requested_) break;
    // A reminder scheduled while the balloons above were being delivered must
    // not wait for the full timeout: recompute the wait immediately.
    if (wake_generation_ != generation) continue;
    // Reminders put back for the next balloon slot are already due, so the
    // loop must come back to them instead of idling.
    if (!reminders_.empty()) has_pending = true;
    // Derive the wait from the clock after delivery so showing a balloon never
    // pushes the next reminder back by the duration of the balloon itself. The
    // balloon gate and the retry back-off are folded in because both delay the
    // next delivery even when the nearest trigger is already in the past;
    // sleeping on that stale deadline would spin until the gate opens.
    int64_t wait_ms = kMaxWaitMs;
    if (has_pending) {
      int64_t target = nearest;
      if (next_delivery_utc_ms_ > target) target = next_delivery_utc_ms_;
      if (retry_not_before_utc_ms_ > target) target = retry_not_before_utc_ms_;
      const int64_t remaining = target - NowUtcMs();
      wait_ms = remaining > 0 ? (std::min)(remaining, kMaxWaitMs) : 0;
    }
    // The predicate closes the lost-wakeup race: if the pending set changes
    // between the check above and the wait, the wait returns immediately
    // instead of sleeping for up to a minute. A timeout still re-runs the
    // loop, which is what recovers from sleep/resume and clock changes.
    cv_.wait_for(lock, std::chrono::milliseconds(wait_ms), [this, generation] {
      return stop_requested_ || wake_generation_ != generation;
    });
  }
}

bool ScheduleReminderNative::DeliverReminder(const ScheduleReminder& reminder) {
  // Nothing to show: drop the entry instead of retrying it forever.
  if (reminder.title.empty() && reminder.body.empty()) return true;
  BalloonRecord record;
  record.payload = reminder.payload;
  record.route = reminder.route;
  record.instance_id =
      reminder.instance_id.empty() ? reminder.id : reminder.instance_id;
  record.date_iso = reminder.date_iso;
  return ShowBalloon(Utf8ToWide(reminder.title), Utf8ToWide(reminder.body),
                     record);
}

void ScheduleReminderNative::CreateTrayWindow() {
  if (tray_hwnd_ != nullptr) return;
  HINSTANCE instance = ::GetModuleHandleW(nullptr);
  WNDCLASSEXW window_class{};
  window_class.cbSize = sizeof(window_class);
  window_class.lpfnWndProc = &ScheduleReminderNative::TrayWndProc;
  window_class.hInstance = instance;
  window_class.lpszClassName = kTrayWindowClass;
  ::RegisterClassExW(&window_class);
  // A plain hidden top-level window is used instead of a message-only window:
  // the shell broadcasts "TaskbarCreated" to top-level windows only, and some
  // Windows versions refuse to show balloon notifications for message-only
  // windows. WS_POPUP without WS_VISIBLE keeps it invisible and out of the
  // taskbar while still receiving the tray callback messages.
  tray_hwnd_ = ::CreateWindowExW(0, kTrayWindowClass, L"", WS_POPUP, 0, 0, 0,
                                 0, nullptr, nullptr, instance, this);
  if (tray_hwnd_ == nullptr) return;
  tray_thread_id_ = ::GetCurrentThreadId();
  taskbar_created_message_ = ::RegisterWindowMessageW(L"TaskbarCreated");
}

bool ScheduleReminderNative::EnsureTrayIcon() {
  if (tray_hwnd_ == nullptr) return false;
  if (tray_icon_added_) return true;
  NOTIFYICONDATAW nid{};
  nid.cbSize = sizeof(nid);
  nid.hWnd = tray_hwnd_;
  nid.uID = kTrayIconId;
  nid.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
  nid.uCallbackMessage = kTrayCallbackMessage;
  nid.hIcon = LoadTrayIcon();
  const std::wstring tooltip = Utf8ToWide(kTrayTooltipUtf8);
  ::lstrcpynW(nid.szTip, tooltip.c_str(),
              static_cast<int>(ARRAYSIZE(nid.szTip)));
  if (!::Shell_NotifyIconW(NIM_ADD, &nid)) return false;
  tray_icon_added_ = true;
  return true;
}

void ScheduleReminderNative::RemoveTrayIcon() {
  if (tray_hwnd_ != nullptr) {
    ::KillTimer(tray_hwnd_, kBalloonDismissTimerId);
  }
  if (tray_hwnd_ == nullptr || !tray_icon_added_) {
    tray_icon_added_ = false;
    return;
  }
  NOTIFYICONDATAW nid{};
  nid.cbSize = sizeof(nid);
  nid.hWnd = tray_hwnd_;
  nid.uID = kTrayIconId;
  ::Shell_NotifyIconW(NIM_DELETE, &nid);
  tray_icon_added_ = false;
}

bool ScheduleReminderNative::ShowBalloon(const std::wstring& title,
                                         const std::wstring& body,
                                         const BalloonRecord& record) {
  if (tray_hwnd_ == nullptr) return false;
  if (::GetCurrentThreadId() != tray_thread_id_) {
    BalloonPayload* payload = new (std::nothrow) BalloonPayload();
    if (payload == nullptr) return false;
    payload->title = title;
    payload->body = body;
    payload->record = record;
    if (!::PostMessageW(tray_hwnd_, kBalloonRequestMessage, 0,
                        reinterpret_cast<LPARAM>(payload))) {
      delete payload;
      return false;
    }
    return true;
  }
  return ShowBalloonNow(title, body, record);
}

bool ScheduleReminderNative::ShowBalloonNow(const std::wstring& title,
                                            const std::wstring& body,
                                            const BalloonRecord& record) {
  if (tray_hwnd_ == nullptr) return false;
  if (!EnsureTrayIcon()) return false;
  NOTIFYICONDATAW nid{};
  nid.cbSize = sizeof(nid);
  nid.hWnd = tray_hwnd_;
  nid.uID = kTrayIconId;
  nid.uFlags = NIF_INFO;
  nid.dwInfoFlags = NIIF_INFO;
  nid.uTimeout = 10000;
  const std::wstring title_text =
      title.empty() ? std::wstring(L"GradeMonitor") : title;
  // The shell shows nothing for an empty szInfo, so a body that is missing
  // falls back to the title instead of dropping the notification silently.
  const std::wstring body_text = body.empty() ? title_text : body;
  ::lstrcpynW(nid.szInfoTitle, title_text.c_str(),
              static_cast<int>(ARRAYSIZE(nid.szInfoTitle)));
  ::lstrcpynW(nid.szInfo, body_text.c_str(),
              static_cast<int>(ARRAYSIZE(nid.szInfo)));
  if (!::Shell_NotifyIconW(NIM_MODIFY, &nid)) {
    // The icon was only added to carry this balloon, so it must not be left
    // behind when the balloon itself could not be shown.
    RemoveTrayIcon();
    return false;
  }
  // Only a balloon the shell accepted may be routed on click; assigning the
  // record before the call would let a failed attempt steal the click of the
  // balloon that is still on screen.
  balloon_ = record;
  // Restart the dismiss timer so the temporary icon disappears once this
  // balloon is gone instead of lingering next to the icon that the Dart tray
  // plugin owns.
  ::SetTimer(tray_hwnd_, kBalloonDismissTimerId, kBalloonDismissDelayMs,
             nullptr);
  return true;
}

void ScheduleReminderNative::HandleBalloonClick() {
  const BalloonRecord record = balloon_;
  balloon_ = BalloonRecord();
  // The temporary tray icon exists only to host the balloon, so it is torn
  // down as soon as the user has acted on it instead of lingering next to the
  // icon the Dart tray plugin owns.
  RemoveTrayIcon();
  if (record.payload.empty() && record.route.empty()) {
    FocusMainWindow();
    return;
  }
  DispatchDeepLink(record);
}

std::string ScheduleReminderNative::BuildDeepLink(
    const BalloonRecord& record) const {
  const std::string prefix = "grademonitor://";
  if (record.payload.compare(0, prefix.size(), prefix) == 0) {
    return record.payload;
  }
  const std::string route =
      record.route.empty() ? std::string("schedule") : record.route;
  std::string link = "grademonitor://schedule?route=" + UrlEncode(route);
  if (!record.instance_id.empty()) {
    link += "&id=" + UrlEncode(record.instance_id);
  }
  if (!record.date_iso.empty()) {
    link += "&dateIso=" + UrlEncode(record.date_iso);
  }
  return link;
}

void ScheduleReminderNative::DispatchDeepLink(const BalloonRecord& record) {
  ScheduleReminderDeepLink link;
  link.deep_link = BuildDeepLink(record);
  link.route = record.route;
  if (link.route.empty()) {
    // A payload such as "grademonitor://auth?route=reauth" carries its own
    // route. Dart reads the route field of the channel map (not the link
    // string), so the route is forwarded explicitly; otherwise the click
    // would degrade into a plain timetable deep link.
    link.route = ExtractDeepLinkRoute(record.payload);
  }
  link.id = record.instance_id;
  link.date_iso = record.date_iso;
  link.payload = record.payload;
  FocusMainWindow();
  if (deep_link_callback_) {
    deep_link_callback_(link);
  }
}

void ScheduleReminderNative::FocusMainWindow() const {
  HWND hwnd = main_hwnd_;
  if (hwnd == nullptr || ::IsWindow(hwnd) == FALSE) return;
  if (::IsIconic(hwnd) != FALSE) {
    ::ShowWindow(hwnd, SW_RESTORE);
  } else {
    ::ShowWindow(hwnd, SW_SHOW);
  }
  ::SetForegroundWindow(hwnd);
  ::BringWindowToTop(hwnd);
  ::SetFocus(hwnd);
}

void ScheduleReminderNative::LoadFromDiskLocked() {
  reminders_.clear();
  const std::wstring path = RemindersFilePath(app_data_dir_);
  if (path.empty()) return;
  std::ifstream file(path, std::ios::binary);
  if (!file.is_open()) return;
  std::ostringstream buffer;
  buffer << file.rdbuf();
  std::vector<ScheduleReminder> loaded;
  if (!ParseRemindersJson(buffer.str(), loaded)) return;
  const int64_t now = NowUtcMs();
  std::vector<ScheduleReminder> kept;
  kept.reserve(loaded.size());
  for (const ScheduleReminder& item : loaded) {
    if (item.trigger_utc_ms > now) kept.push_back(item);
  }
  std::sort(kept.begin(), kept.end(),
            [](const ScheduleReminder& a, const ScheduleReminder& b) {
              return a.trigger_utc_ms < b.trigger_utc_ms;
            });
  if (kept.size() > kMaxReminders) kept.resize(kMaxReminders);
  reminders_.swap(kept);
}

void ScheduleReminderNative::SaveToDiskLocked() const {
  const std::wstring path = RemindersFilePath(app_data_dir_);
  if (path.empty()) return;
  std::string json;
  json.reserve(256 + reminders_.size() * 256);
  json += "{\"version\":1,\"reminders\":[";
  for (size_t i = 0; i < reminders_.size(); ++i) {
    if (i > 0) json.push_back(',');
    const ScheduleReminder& item = reminders_[i];
    json += "{\"id\":";
    AppendJsonEscaped(json, item.id);
    json += ",\"instanceId\":";
    AppendJsonEscaped(json, item.instance_id);
    json += ",\"title\":";
    AppendJsonEscaped(json, item.title);
    json += ",\"body\":";
    AppendJsonEscaped(json, item.body);
    json += ",\"route\":";
    AppendJsonEscaped(json, item.route);
    json += ",\"eventId\":";
    AppendJsonEscaped(json, item.event_id);
    json += ",\"dateIso\":";
    AppendJsonEscaped(json, item.date_iso);
    json += ",\"payload\":";
    AppendJsonEscaped(json, item.payload);
    json += ",\"triggerAtUtcMs\":";
    json += std::to_string(item.trigger_utc_ms);
    json.push_back('}');
  }
  json += "]}";
  // Write to a sibling file and swap it in: a crash halfway through the write
  // would otherwise leave truncated JSON behind, and an unparsable file makes
  // every pending reminder disappear on the next start.
  const std::wstring temp_path = path + L".tmp";
  {
    std::ofstream file(temp_path, std::ios::binary | std::ios::trunc);
    if (!file.is_open()) return;
    file.write(json.data(), static_cast<std::streamsize>(json.size()));
    file.flush();
    if (!file.good()) return;
  }
  ::MoveFileExW(temp_path.c_str(), path.c_str(),
                 MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH);
}

LRESULT CALLBACK ScheduleReminderNative::TrayWndProc(HWND hwnd, UINT message,
                                                     WPARAM wparam,
                                                     LPARAM lparam) noexcept {
  ScheduleReminderNative* self = nullptr;
  if (message == WM_NCCREATE) {
    const auto* create = reinterpret_cast<const CREATESTRUCTW*>(lparam);
    if (create != nullptr) {
      self = static_cast<ScheduleReminderNative*>(create->lpCreateParams);
    }
    if (self != nullptr) {
      ::SetWindowLongPtrW(hwnd, GWLP_USERDATA,
                          reinterpret_cast<LONG_PTR>(self));
    }
  } else {
    self = reinterpret_cast<ScheduleReminderNative*>(
        ::GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  }
  if (self != nullptr) {
    return self->HandleTrayMessage(hwnd, message, wparam, lparam);
  }
  return ::DefWindowProcW(hwnd, message, wparam, lparam);
}

LRESULT ScheduleReminderNative::HandleTrayMessage(HWND hwnd, UINT message,
                                                  WPARAM wparam,
                                                  LPARAM lparam) noexcept {
  if (taskbar_created_message_ != 0 && message == taskbar_created_message_) {
    tray_icon_added_ = false;
    EnsureTrayIcon();
    return 0;
  }
  if (message == kBalloonRequestMessage) {
    auto* payload = reinterpret_cast<BalloonPayload*>(lparam);
    if (payload != nullptr) {
      ShowBalloonNow(payload->title, payload->body, payload->record);
      delete payload;
    }
    return 0;
  }
  if (message == kTrayCallbackMessage) {
    switch (LOWORD(lparam)) {
      case NIN_BALLOONUSERCLICK:
        HandleBalloonClick();
        break;
      case WM_LBUTTONUP:
      case WM_LBUTTONDBLCLK:
      case WM_RBUTTONUP:
      case WM_CONTEXTMENU:
        FocusMainWindow();
        break;
      default:
        break;
    }
    return 0;
  }
  switch (message) {
    case WM_TIMER:
      if (wparam == kBalloonDismissTimerId) {
        // The icon is dropped but the record is kept: a click on the balloon
        // that is still sitting in the notification centre has to route to the
        // same reminder instead of being ignored.
        RemoveTrayIcon();
        return 0;
      }
      break;
    case WM_ENDSESSION:
      if (wparam != 0) RemoveTrayIcon();
      return 0;
    case WM_DESTROY:
      RemoveTrayIcon();
      tray_hwnd_ = nullptr;
      return 0;
    default:
      break;
  }
  return ::DefWindowProcW(hwnd, message, wparam, lparam);
}
