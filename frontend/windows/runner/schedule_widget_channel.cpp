#include "schedule_widget_channel.h"

#include <shlobj.h>

#include <cctype>
#include <cstdint>
#include <cstdlib>
#include <fstream>
#include <map>
#include <sstream>
#include <string>
#include <utility>
#include <vector>

#include "widget_host_ipc.h"
#include "widget_snapshot_store.h"

namespace {

constexpr char kChannelName[] = "com.grademonitor.app/schedule_widget";

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) return L"";
  int needed = ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(),
                                     static_cast<int>(utf8.size()), nullptr, 0);
  if (needed <= 0) return L"";
  std::wstring out(static_cast<size_t>(needed), L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                        out.data(), needed);
  return out;
}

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

void EnsureDirectoryExists(const std::wstring& dir) {
  if (dir.empty()) return;
  ::SHCreateDirectoryExW(nullptr, dir.c_str(), nullptr);
}

// Lightweight exception-free JSON value for _HAS_EXCEPTIONS=0 builds.
struct JsonValue {
  enum class Type { Null, Bool, Number, String, Array, Object };
  Type type = Type::Null;
  bool bool_val = false;
  double num_val = 0.0;
  int64_t int_val = 0;
  std::string str_val;
  std::vector<JsonValue> arr_val;
  std::map<std::string, JsonValue> obj_val;

  const JsonValue* Get(const char* key) const {
    if (type != Type::Object) return nullptr;
    auto it = obj_val.find(key);
    return it == obj_val.end() ? nullptr : &it->second;
  }

  std::string AsString(const std::string& fallback = "") const {
    return type == Type::String ? str_val : fallback;
  }

  int64_t AsInt64(int64_t fallback = 0) const {
    if (type == Type::Number) return int_val;
    return fallback;
  }

  bool AsBool(bool fallback = false) const {
    return type == Type::Bool ? bool_val : fallback;
  }
};

class JsonParser {
 public:
  explicit JsonParser(const std::string& src) : src_(src) {}

  bool Parse(JsonValue& out) {
    SkipWs();
    if (!ParseValue(out)) return false;
    SkipWs();
    return true;
  }

 private:
  void SkipWs() {
    while (pos_ < src_.size() &&
           (src_[pos_] == ' ' || src_[pos_] == '\t' || src_[pos_] == '\r' ||
            src_[pos_] == '\n')) {
      ++pos_;
    }
  }

  bool Match(char c) {
    SkipWs();
    if (pos_ < src_.size() && src_[pos_] == c) {
      ++pos_;
      return true;
    }
    return false;
  }

  static void AppendUtf8(std::string& out, uint32_t cp) {
    if (cp <= 0x7F) {
      out.push_back(static_cast<char>(cp));
    } else if (cp <= 0x7FF) {
      out.push_back(static_cast<char>(0xC0 | ((cp >> 6) & 0x1F)));
      out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    } else if (cp <= 0xFFFF) {
      out.push_back(static_cast<char>(0xE0 | ((cp >> 12) & 0x0F)));
      out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
      out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    } else if (cp <= 0x10FFFF) {
      out.push_back(static_cast<char>(0xF0 | ((cp >> 18) & 0x07)));
      out.push_back(static_cast<char>(0x80 | ((cp >> 12) & 0x3F)));
      out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
      out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    }
  }

  bool ParseHex4(uint32_t& out_cp) {
    if (pos_ + 4 > src_.size()) return false;
    uint32_t val = 0;
    for (int i = 0; i < 4; ++i) {
      char c = src_[pos_++];
      val <<= 4;
      if (c >= '0' && c <= '9') {
        val |= static_cast<uint32_t>(c - '0');
      } else if (c >= 'a' && c <= 'f') {
        val |= static_cast<uint32_t>(10 + (c - 'a'));
      } else if (c >= 'A' && c <= 'F') {
        val |= static_cast<uint32_t>(10 + (c - 'A'));
      } else {
        return false;
      }
    }
    out_cp = val;
    return true;
  }

  bool ParseString(std::string& out) {
    if (pos_ >= src_.size() || src_[pos_] != '"') return false;
    ++pos_;
    out.clear();
    while (pos_ < src_.size()) {
      char c = src_[pos_++];
      if (c == '"') return true;
      if (c == '\\') {
        if (pos_ >= src_.size()) return false;
        char esc = src_[pos_++];
        switch (esc) {
          case '"':
          case '\\':
          case '/':
            out.push_back(esc);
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
            uint32_t cp = 0;
            if (!ParseHex4(cp)) return false;
            if (cp >= 0xD800 && cp <= 0xDBFF && pos_ + 6 <= src_.size() &&
                src_[pos_] == '\\' && src_[pos_ + 1] == 'u') {
              pos_ += 2;
              uint32_t low = 0;
              if (!ParseHex4(low)) return false;
              if (low >= 0xDC00 && low <= 0xDFFF) {
                cp = 0x10000 + (((cp - 0xD800) << 10) | (low - 0xDC00));
              }
            }
            AppendUtf8(out, cp);
            break;
          }
          default:
            out.push_back(esc);
            break;
        }
      } else {
        out.push_back(c);
      }
    }
    return false;
  }

  bool ParseNumber(JsonValue& out) {
    size_t start = pos_;
    if (src_[pos_] == '-') ++pos_;
    while (pos_ < src_.size() &&
           (std::isdigit(static_cast<unsigned char>(src_[pos_])) ||
            src_[pos_] == '.' || src_[pos_] == 'e' || src_[pos_] == 'E' ||
            src_[pos_] == '+' || src_[pos_] == '-')) {
      ++pos_;
    }
    if (pos_ == start) return false;
    std::string token = src_.substr(start, pos_ - start);
    out.type = JsonValue::Type::Number;
    out.int_val = std::strtoll(token.c_str(), nullptr, 10);
    out.num_val = std::strtod(token.c_str(), nullptr);
    return true;
  }

  bool ParseArray(JsonValue& out) {
    if (!Match('[')) return false;
    out.type = JsonValue::Type::Array;
    SkipWs();
    if (pos_ < src_.size() && src_[pos_] == ']') {
      ++pos_;
      return true;
    }
    while (pos_ < src_.size()) {
      JsonValue elem;
      if (!ParseValue(elem)) return false;
      out.arr_val.push_back(std::move(elem));
      SkipWs();
      if (Match(',')) continue;
      if (Match(']')) return true;
      return false;
    }
    return false;
  }

  bool ParseObject(JsonValue& out) {
    if (!Match('{')) return false;
    out.type = JsonValue::Type::Object;
    SkipWs();
    if (pos_ < src_.size() && src_[pos_] == '}') {
      ++pos_;
      return true;
    }
    while (pos_ < src_.size()) {
      SkipWs();
      std::string key;
      if (!ParseString(key)) return false;
      if (!Match(':')) return false;
      JsonValue val;
      if (!ParseValue(val)) return false;
      out.obj_val[std::move(key)] = std::move(val);
      SkipWs();
      if (Match(',')) continue;
      if (Match('}')) return true;
      return false;
    }
    return false;
  }

  bool ParseValue(JsonValue& out) {
    SkipWs();
    if (pos_ >= src_.size()) return false;
    char c = src_[pos_];
    if (c == '{') return ParseObject(out);
    if (c == '[') return ParseArray(out);
    if (c == '"') {
      out.type = JsonValue::Type::String;
      return ParseString(out.str_val);
    }
    if (src_.compare(pos_, 4, "true") == 0) {
      pos_ += 4;
      out.type = JsonValue::Type::Bool;
      out.bool_val = true;
      return true;
    }
    if (src_.compare(pos_, 5, "false") == 0) {
      pos_ += 5;
      out.type = JsonValue::Type::Bool;
      out.bool_val = false;
      return true;
    }
    if (src_.compare(pos_, 4, "null") == 0) {
      pos_ += 4;
      out.type = JsonValue::Type::Null;
      return true;
    }
    if (c == '-' || std::isdigit(static_cast<unsigned char>(c))) {
      return ParseNumber(out);
    }
    return false;
  }

  const std::string& src_;
  size_t pos_ = 0;
};

uint32_t ParseColorString(const std::string& s, uint32_t fallback) {
  if (s.empty()) return fallback;
  std::string hex = s;
  if (hex[0] == '#') {
    hex = hex.substr(1);
  } else if (hex.size() > 2 && hex[0] == '0' &&
             (hex[1] == 'x' || hex[1] == 'X')) {
    hex = hex.substr(2);
  }
  if (hex.size() != 6 && hex.size() != 8) return fallback;
  char* end_ptr = nullptr;
  unsigned long val = std::strtoul(hex.c_str(), &end_ptr, 16);
  if (end_ptr == nullptr || *end_ptr != '\0') return fallback;
  if (hex.size() == 6) {
    return 0xFF000000u | static_cast<uint32_t>(val);
  }
  return static_cast<uint32_t>(val);
}

uint32_t ParseColorValue(const JsonValue* v, uint32_t fallback) {
  if (v == nullptr) return fallback;
  if (v->type == JsonValue::Type::String) {
    return ParseColorString(v->str_val, fallback);
  }
  if (v->type == JsonValue::Type::Number) {
    return static_cast<uint32_t>(v->int_val);
  }
  return fallback;
}

std::wstring MapEmptyStateText(const JsonValue& root) {
  if (const auto* msg = root.Get("emptyText")) {
    std::string s = msg->AsString();
    if (!s.empty()) return Utf8ToWide(s);
  }
  std::string state;
  if (const auto* st = root.Get("state")) {
    state = st->AsString();
  } else if (const auto* st2 = root.Get("status")) {
    state = st2->AsString();
  } else if (const auto* st3 = root.Get("emptyState")) {
    state = st3->AsString();
  }

  if (state == "logged_out" || state == "not_logged_in" ||
      state == "login_required" || state == "unauthenticated") {
    return L"点击登录";
  }
  if (state == "not_synced" || state == "need_sync" ||
      state == "empty_sync") {
    return L"点击同步课表";
  }
  if (state == "sync_error" || state == "error" || state == "resync" ||
      state == "expired") {
    return L"点击重新同步";
  }
  if (state == "empty" || state == "no_more_classes" || state == "none") {
    return L"暂无后续日程";
  }

  if (const auto* logged_in = root.Get("loggedIn")) {
    if (logged_in->type == JsonValue::Type::Bool && !logged_in->bool_val) {
      return L"点击登录";
    }
  }
  if (const auto* synced = root.Get("synced")) {
    if (synced->type == JsonValue::Type::Bool && !synced->bool_val) {
      return L"点击同步课表";
    }
  }
  if (const auto* has_err = root.Get("hasError")) {
    if (has_err->type == JsonValue::Type::Bool && has_err->bool_val) {
      return L"点击重新同步";
    }
  }
  return L"暂无后续日程";
}

bool ParseSnapshotFromJson(const std::string& json_utf8,
                           ScheduleWidgetSnapshot& out) {
  JsonValue root;
  JsonParser parser(json_utf8);
  if (!parser.Parse(root) || root.type != JsonValue::Type::Object) {
    return false;
  }

  out = ScheduleWidgetSnapshot{};
  if (const auto* tw = root.Get("teachingWeek")) {
    out.teaching_week = static_cast<int>(tw->AsInt64(0));
  }
  out.empty_state_text = MapEmptyStateText(root);

  if (const auto* theme = root.Get("theme")) {
    if (const auto* mode = theme->Get("mode")) {
      std::string m = mode->AsString("system");
      if (m == "light" || m == "dark" || m == "system") {
        out.theme.mode = m;
      }
    }
    if (const auto* light = theme->Get("light")) {
      out.theme.light_surface =
          ParseColorValue(light->Get("surface"), out.theme.light_surface);
      out.theme.light_on_surface =
          ParseColorValue(light->Get("onSurface"), out.theme.light_on_surface);
      out.theme.light_primary =
          ParseColorValue(light->Get("primary"), out.theme.light_primary);
    }
    if (const auto* dark = theme->Get("dark")) {
      out.theme.dark_surface =
          ParseColorValue(dark->Get("surface"), out.theme.dark_surface);
      out.theme.dark_on_surface =
          ParseColorValue(dark->Get("onSurface"), out.theme.dark_on_surface);
      out.theme.dark_primary =
          ParseColorValue(dark->Get("primary"), out.theme.dark_primary);
    }
    // Also support flat theme object (surface / onSurface / primary directly).
    if (theme->Get("surface") != nullptr) {
      uint32_t surf =
          ParseColorValue(theme->Get("surface"), out.theme.light_surface);
      uint32_t on_surf =
          ParseColorValue(theme->Get("onSurface"), out.theme.light_on_surface);
      uint32_t prim =
          ParseColorValue(theme->Get("primary"), out.theme.light_primary);
      if (out.theme.mode == "dark") {
        out.theme.dark_surface = surf;
        out.theme.dark_on_surface = on_surf;
        out.theme.dark_primary = prim;
      } else {
        out.theme.light_surface = surf;
        out.theme.light_on_surface = on_surf;
        out.theme.light_primary = prim;
      }
    }
  }

  const JsonValue* items = root.Get("items");
  if (items == nullptr) items = root.Get("events");
  if (items == nullptr) items = root.Get("courses");
  if (items != nullptr && items->type == JsonValue::Type::Array) {
    for (const auto& elem : items->arr_val) {
      if (elem.type != JsonValue::Type::Object) continue;
      ScheduleWidgetItem item;
      if (const auto* v = elem.Get("title")) {
        item.title = Utf8ToWide(v->AsString());
      }
      if (const auto* v = elem.Get("location")) {
        item.location = Utf8ToWide(v->AsString());
      }
      if (const auto* v = elem.Get("teacher")) {
        item.teacher = Utf8ToWide(v->AsString());
      }
      if (const auto* v = elem.Get("startTimeText")) {
        item.start_time_text = Utf8ToWide(v->AsString());
      }
      if (const auto* v = elem.Get("endTimeText")) {
        item.end_time_text = Utf8ToWide(v->AsString());
      }
      if (const auto* v = elem.Get("startUtcMs")) {
        item.start_utc_ms = v->AsInt64(0);
      }
      if (const auto* v = elem.Get("endUtcMs")) {
        item.end_utc_ms = v->AsInt64(0);
      }
      out.items.push_back(std::move(item));
    }
  }
  return true;
}

void EscapeJsonString(std::ostringstream& os, const std::string& s) {
  os << '"';
  for (unsigned char c : s) {
    switch (c) {
      case '"':
        os << "\\\"";
        break;
      case '\\':
        os << "\\\\";
        break;
      case '\b':
        os << "\\b";
        break;
      case '\f':
        os << "\\f";
        break;
      case '\n':
        os << "\\n";
        break;
      case '\r':
        os << "\\r";
        break;
      case '\t':
        os << "\\t";
        break;
      default:
        os << static_cast<char>(c);
        break;
    }
  }
  os << '"';
}

void EncodableToJson(std::ostringstream& os, const flutter::EncodableValue& val) {
  if (val.IsNull()) {
    os << "null";
  } else if (const auto* b = std::get_if<bool>(&val)) {
    os << (*b ? "true" : "false");
  } else if (const auto* i32 = std::get_if<int32_t>(&val)) {
    os << *i32;
  } else if (const auto* i64 = std::get_if<int64_t>(&val)) {
    os << *i64;
  } else if (const auto* d = std::get_if<double>(&val)) {
    os << *d;
  } else if (const auto* s = std::get_if<std::string>(&val)) {
    EscapeJsonString(os, *s);
  } else if (const auto* list = std::get_if<flutter::EncodableList>(&val)) {
    os << '[';
    for (size_t i = 0; i < list->size(); ++i) {
      if (i > 0) os << ',';
      EncodableToJson(os, (*list)[i]);
    }
    os << ']';
  } else if (const auto* map = std::get_if<flutter::EncodableMap>(&val)) {
    os << '{';
    bool first = true;
    for (const auto& kv : *map) {
      const auto* key_str = std::get_if<std::string>(&kv.first);
      if (key_str == nullptr) continue;
      if (!first) os << ',';
      first = false;
      EscapeJsonString(os, *key_str);
      os << ':';
      EncodableToJson(os, kv.second);
    }
    os << '}';
  } else {
    os << "null";
  }
}

// Reads the int64 fields the Dart layer may encode as int, int64 or double.
int64_t ReadInt64Field(const flutter::EncodableMap& map, const char* key) {
  auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) return 0;
  if (const auto* i32 = std::get_if<int32_t>(&it->second)) return *i32;
  if (const auto* i64 = std::get_if<int64_t>(&it->second)) return *i64;
  if (const auto* d = std::get_if<double>(&it->second)) {
    if (d != nullptr && *d == *d) return static_cast<int64_t>(*d);
    return 0;
  }
  return 0;
}

std::string ReadStringField(const flutter::EncodableMap& map, const char* key) {
  auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) return std::string();
  if (const auto* s = std::get_if<std::string>(&it->second)) return *s;
  return std::string();
}

// Collects one reminder map. Either scheduledAtUtcMs or triggerAtUtcMs may
// carry the UTC trigger time; triggerAtUtcMs wins when both are present.
ScheduleReminder ParseReminderMap(const flutter::EncodableMap& map) {
  ScheduleReminder reminder;
  reminder.id = ReadStringField(map, "id");
  reminder.instance_id = ReadStringField(map, "instanceId");
  reminder.title = ReadStringField(map, "title");
  reminder.body = ReadStringField(map, "body");
  reminder.route = ReadStringField(map, "route");
  reminder.event_id = ReadStringField(map, "eventId");
  reminder.date_iso = ReadStringField(map, "dateIso");
  reminder.payload = ReadStringField(map, "payload");
  reminder.trigger_utc_ms = ReadInt64Field(map, "triggerAtUtcMs");
  if (reminder.trigger_utc_ms <= 0) {
    reminder.trigger_utc_ms = ReadInt64Field(map, "scheduledAtUtcMs");
  }
  return reminder;
}

}  // namespace

ScheduleWidgetChannel::ScheduleWidgetChannel() = default;

ScheduleWidgetChannel::~ScheduleWidgetChannel() { Shutdown(); }

void ScheduleWidgetChannel::Initialize(flutter::BinaryMessenger* messenger,
                                       HWND main_hwnd) {
  main_hwnd_ = main_hwnd;
  widget_window_ = std::make_unique<ScheduleWidgetWindow>();
  widget_window_->SetMainWindow(main_hwnd_);
  widget_window_->SetDeepLinkCallback([this](const std::string& deep_link) {
    // The desktop widget only ever reports its generic trigger, but keep the
    // conversion in one place so both paths hand Dart the same Map shape.
    ScheduleReminderDeepLink link;
    link.deep_link = deep_link;
    EmitDeepLink(link);
  });

  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, kChannelName, &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        HandleMethodCall(call, std::move(result));
      });

  enabled_ = LoadConfigEnabled();
  if (enabled_) {
    ScheduleWidgetSnapshot snapshot;
    if (LoadSnapshotFromDisk(snapshot)) {
      widget_window_->UpdateSnapshot(snapshot);
    }
    widget_window_->CreateAndShow();
  }

  reminder_native_ = std::make_unique<ScheduleReminderNative>();
  reminder_native_->SetMainWindow(main_hwnd_);
  reminder_native_->SetDeepLinkCallback(
      [this](const ScheduleReminderDeepLink& link) { EmitDeepLink(link); });
  reminder_native_->Start();
}

void ScheduleWidgetChannel::Shutdown() {
  if (reminder_native_) {
    reminder_native_->Shutdown();
    reminder_native_.reset();
  }
  channel_.reset();
  if (widget_window_) {
    widget_window_->Destroy();
    widget_window_.reset();
  }
}

void ScheduleWidgetChannel::SetInitialDeepLink(const std::string& deep_link) {
  if (deep_link.empty()) return;
  // Dart only understands the Map form, so a bare link is wrapped as one.
  flutter::EncodableMap args;
  args[flutter::EncodableValue("deepLink")] =
      flutter::EncodableValue(deep_link);
  pending_deep_link_ = flutter::EncodableValue(args);
}

void ScheduleWidgetChannel::EmitDeepLink(const ScheduleReminderDeepLink& link) {
  if (link.deep_link.empty()) return;
  flutter::EncodableMap args;
  args[flutter::EncodableValue("deepLink")] =
      flutter::EncodableValue(link.deep_link);
  if (!link.route.empty()) {
    args[flutter::EncodableValue("route")] =
        flutter::EncodableValue(link.route);
  }
  if (!link.id.empty()) {
    args[flutter::EncodableValue("id")] = flutter::EncodableValue(link.id);
  }
  if (!link.date_iso.empty()) {
    args[flutter::EncodableValue("dateIso")] =
        flutter::EncodableValue(link.date_iso);
  }
  if (!link.payload.empty()) {
    args[flutter::EncodableValue("payload")] =
        flutter::EncodableValue(link.payload);
  }
  EmitDeepLinkValue(flutter::EncodableValue(args));
}

void ScheduleWidgetChannel::EmitDeepLinkValue(
    const flutter::EncodableValue& value) {
  pending_deep_link_ = value;
  if (!channel_) return;
  pending_deep_link_ = flutter::EncodableValue();
  channel_->InvokeMethod("onDeepLink",
                         std::make_unique<flutter::EncodableValue>(value));
}

void ScheduleWidgetChannel::HandleScheduleNativeReminders(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  std::vector<ScheduleReminder> reminders;
  if (call.arguments() != nullptr) {
    if (const auto* args =
            std::get_if<flutter::EncodableMap>(call.arguments())) {
      auto it = args->find(flutter::EncodableValue("reminders"));
      if (it != args->end()) {
        if (const auto* list =
                std::get_if<flutter::EncodableList>(&it->second)) {
          reminders.reserve(list->size());
          for (const flutter::EncodableValue& entry : *list) {
            const auto* item = std::get_if<flutter::EncodableMap>(&entry);
            if (item == nullptr) continue;
            reminders.push_back(ParseReminderMap(*item));
          }
        }
      }
    }
  }
  const bool ok = reminder_native_ != nullptr &&
                  reminder_native_->ScheduleReminders(reminders);
  result->Success(flutter::EncodableValue(ok));
}

void ScheduleWidgetChannel::HandleShowSystemNotification(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  std::string title;
  std::string body;
  std::string payload;
  if (call.arguments() != nullptr) {
    if (const auto* args =
            std::get_if<flutter::EncodableMap>(call.arguments())) {
      title = ReadStringField(*args, "title");
      body = ReadStringField(*args, "body");
      payload = ReadStringField(*args, "payload");
    }
  }
  // 原生层未初始化时返回 false，让 Dart 侧回退到 PowerShell Toast，
  // 而不是谎报"已投递"导致通知彻底丢失。
  if (reminder_native_ == nullptr) {
    result->Success(flutter::EncodableValue(false));
    return;
  }
  const bool shown =
      reminder_native_->ShowSystemNotification(title, body, payload);
  result->Success(flutter::EncodableValue(shown));
}

void ScheduleWidgetChannel::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& method = call.method_name();

  if (method == "updateWidgetSnapshot") {
    std::string json_utf8;
    if (call.arguments() != nullptr) {
      if (const auto* s = std::get_if<std::string>(call.arguments())) {
        json_utf8 = *s;
      } else if (std::get_if<flutter::EncodableMap>(call.arguments()) !=
                 nullptr) {
        std::ostringstream os;
        EncodableToJson(os, *call.arguments());
        json_utf8 = os.str();
      }
    }

    if (json_utf8.empty()) {
      ScheduleWidgetSnapshot snapshot;
      if (LoadSnapshotFromDisk(snapshot) && widget_window_) {
        widget_window_->UpdateSnapshot(snapshot);
      }
      result->Success(flutter::EncodableValue(true));
      return;
    }

    ScheduleWidgetSnapshot snapshot;
    if (ParseSnapshotFromJson(json_utf8, snapshot)) {
      SaveSnapshotJsonToDisk(json_utf8);
      if (widget_window_) {
        widget_window_->UpdateSnapshot(snapshot);
      }
      result->Success(flutter::EncodableValue(true));
    } else {
      result->Error("invalid_snapshot", "Failed to parse widget snapshot JSON");
    }
    return;
  }

  if (method == "clearWidgetSnapshot") {
    DeleteSnapshotFromDisk();
    if (widget_window_) {
      widget_window_->ClearSnapshot();
    }
    result->Success(flutter::EncodableValue(true));
    return;
  }

  if (method == "setDesktopWidgetEnabled") {
    bool new_enabled = false;
    if (call.arguments() != nullptr) {
      if (const auto* b = std::get_if<bool>(call.arguments())) {
        new_enabled = *b;
      } else if (const auto* map =
                     std::get_if<flutter::EncodableMap>(call.arguments())) {
        auto it = map->find(flutter::EncodableValue("enabled"));
        if (it != map->end()) {
          if (const auto* bv = std::get_if<bool>(&it->second)) {
            new_enabled = *bv;
          }
        }
      }
    }

    enabled_ = new_enabled;
    SaveConfigEnabled(enabled_);
    if (widget_window_) {
      if (enabled_) {
        ScheduleWidgetSnapshot snapshot;
        if (LoadSnapshotFromDisk(snapshot)) {
          widget_window_->UpdateSnapshot(snapshot);
        }
        widget_window_->CreateAndShow();
      } else {
        widget_window_->Destroy();
      }
    }
    result->Success(flutter::EncodableValue(true));
    return;
  }

  if (method == "isDesktopWidgetEnabled") {
    result->Success(flutter::EncodableValue(enabled_));
    return;
  }

  if (method == "hideDesktopWidget") {
    // Close the widget window for this session only; the persisted config is
    // left untouched so the widget can be shown again later / next launch.
    if (widget_window_) {
      widget_window_->Destroy();
    }
    result->Success(flutter::EncodableValue(true));
    return;
  }

  if (method == "detachWidgetToStandalone") {
    // Hand the widget over to a detached widget-only process so it survives
    // this app exiting ("退出但保留小组件").
    enabled_ = true;
    SaveConfigEnabled(true);

    wchar_t exe_path[MAX_PATH] = {};
    const DWORD exe_len = ::GetModuleFileNameW(nullptr, exe_path, MAX_PATH);
    if (exe_len == 0 || exe_len >= MAX_PATH) {
      result->Success(flutter::EncodableValue(false));
      return;
    }

    // Hide our own widget before the host captures its blurred backdrop, so
    // the host does not accidentally capture (and blur) our window.
    if (widget_window_) {
      widget_window_->Destroy();
    }

    HANDLE ready_event = ::CreateEventW(nullptr, FALSE, FALSE,
                                        widget_host_ipc::kReadyEventName);
    if (ready_event != nullptr) {
      ::ResetEvent(ready_event);
    }

    std::wstring cmdline = L"\"" + std::wstring(exe_path) + L"\" " +
                           widget_host_ipc::kWidgetOnlyArg;
    STARTUPINFOW startup{};
    startup.cb = sizeof(startup);
    PROCESS_INFORMATION process{};
    const BOOL launched = ::CreateProcessW(
        exe_path, cmdline.data(), nullptr, nullptr, FALSE, 0, nullptr, nullptr,
        &startup, &process);

    bool ok = false;
    if (launched) {
      ::CloseHandle(process.hThread);
      if (ready_event != nullptr) {
        ok = ::WaitForSingleObject(ready_event, 2500) == WAIT_OBJECT_0;
      } else {
        ok = true;
      }
      if (!ok) {
        ::TerminateProcess(process.hProcess, 0);
      }
      ::CloseHandle(process.hProcess);
    }
    if (ready_event != nullptr) {
      ::CloseHandle(ready_event);
    }
    if (!ok && widget_window_) {
      // Failed to launch the host; restore our own widget so the user does
      // not lose it.
      widget_window_->CreateAndShow();
    }
    result->Success(flutter::EncodableValue(ok));
    return;
  }

  if (method == "getInitialDeepLink") {
    if (pending_deep_link_.IsNull()) {
      result->Success(flutter::EncodableValue());
    } else {
      flutter::EncodableValue link = std::move(pending_deep_link_);
      pending_deep_link_ = flutter::EncodableValue();
      result->Success(link);
    }
    return;
  }

  if (method == "scheduleNativeReminders") {
    HandleScheduleNativeReminders(call, std::move(result));
    return;
  }

  if (method == "cancelAllScheduleReminders") {
    if (reminder_native_) {
      reminder_native_->CancelAll();
    }
    result->Success(flutter::EncodableValue(true));
    return;
  }

  if (method == "showSystemNotification") {
    HandleShowSystemNotification(call, std::move(result));
    return;
  }

  if (method == "cancelAuthNotifications") {
    // Windows 的托盘气泡没有持久队列（系统自行回收），无需按前缀清理。
    result->Success(flutter::EncodableValue(true));
    return;
  }

  result->NotImplemented();
}

bool ScheduleWidgetChannel::LoadConfigEnabled() const {
  std::wstring dir = GetAppDataGradeMonitorDir();
  if (dir.empty()) return false;
  std::wstring path = dir + L"\\widget_config.json";
  std::ifstream file(path, std::ios::binary);
  if (!file.is_open()) return false;
  std::ostringstream ss;
  ss << file.rdbuf();
  JsonValue root;
  JsonParser parser(ss.str());
  if (!parser.Parse(root) || root.type != JsonValue::Type::Object) {
    return false;
  }
  if (const auto* v = root.Get("desktop_widget_enabled")) {
    return v->AsBool(false);
  }
  return false;
}

void ScheduleWidgetChannel::SaveConfigEnabled(bool enabled) const {
  std::wstring dir = GetAppDataGradeMonitorDir();
  if (dir.empty()) return;
  EnsureDirectoryExists(dir);
  std::wstring path = dir + L"\\widget_config.json";
  std::ofstream file(path, std::ios::binary | std::ios::trunc);
  if (file.is_open()) {
    file << "{\"desktop_widget_enabled\":" << (enabled ? "true" : "false")
         << "}";
  }
}

bool ScheduleWidgetChannel::LoadSnapshotFromDisk(
    ScheduleWidgetSnapshot& out_snapshot) const {
  std::wstring dir = GetAppDataGradeMonitorDir();
  if (dir.empty()) return false;
  std::wstring path = dir + L"\\widget_snapshot.json";
  std::ifstream file(path, std::ios::binary);
  if (!file.is_open()) return false;
  std::ostringstream ss;
  ss << file.rdbuf();
  return ParseSnapshotFromJson(ss.str(), out_snapshot);
}

void ScheduleWidgetChannel::SaveSnapshotJsonToDisk(
    const std::string& json_utf8) const {
  std::wstring dir = GetAppDataGradeMonitorDir();
  if (dir.empty()) return;
  EnsureDirectoryExists(dir);
  std::wstring path = dir + L"\\widget_snapshot.json";
  std::ofstream file(path, std::ios::binary | std::ios::trunc);
  if (file.is_open()) {
    file.write(json_utf8.data(),
               static_cast<std::streamsize>(json_utf8.size()));
  }
}

void ScheduleWidgetChannel::DeleteSnapshotFromDisk() const {
  std::wstring dir = GetAppDataGradeMonitorDir();
  if (dir.empty()) return;
  std::wstring path = dir + L"\\widget_snapshot.json";
  ::DeleteFileW(path.c_str());
}

bool LoadWidgetConfigEnabledFromDiskStore() {
  std::wstring dir = GetAppDataGradeMonitorDir();
  if (dir.empty()) return false;
  std::wstring path = dir + L"\\widget_config.json";
  std::ifstream file(path, std::ios::binary);
  if (!file.is_open()) return false;
  std::ostringstream ss;
  ss << file.rdbuf();
  JsonValue root;
  JsonParser parser(ss.str());
  if (!parser.Parse(root) || root.type != JsonValue::Type::Object) {
    return false;
  }
  if (const auto* v = root.Get("desktop_widget_enabled")) {
    return v->AsBool(false);
  }
  return false;
}

bool LoadWidgetSnapshotFromDiskStore(ScheduleWidgetSnapshot& out_snapshot) {
  std::wstring dir = GetAppDataGradeMonitorDir();
  if (dir.empty()) return false;
  std::wstring path = dir + L"\\widget_snapshot.json";
  std::ifstream file(path, std::ios::binary);
  if (!file.is_open()) return false;
  std::ostringstream ss;
  ss << file.rdbuf();
  return ParseSnapshotFromJson(ss.str(), out_snapshot);
}
