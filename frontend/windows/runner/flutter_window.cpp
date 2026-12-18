#include "flutter_window.h"

#include <commdlg.h>
#include <shellapi.h>

#include <algorithm>
#include <cstdint>
#include <cstring>
#include <fstream>
#include <optional>
#include <string>
#include <vector>

#include "flutter/generated_plugin_registrant.h"

namespace {

constexpr size_t kMaxQrImageBytes = 24 * 1024 * 1024;

std::string WideToUtf8(const std::wstring& wide) {
  if (wide.empty()) return {};
  int size = WideCharToMultiByte(CP_UTF8, 0, wide.data(),
                                 static_cast<int>(wide.size()), nullptr, 0,
                                 nullptr, nullptr);
  if (size <= 0) return {};
  std::string out(static_cast<size_t>(size), '\0');
  WideCharToMultiByte(CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()),
                      out.data(), size, nullptr, nullptr);
  return out;
}

std::string FileNameFromPath(const std::wstring& path) {
  size_t pos = path.find_last_of(L"\\/");
  std::wstring base = pos == std::wstring::npos ? path : path.substr(pos + 1);
  return WideToUtf8(base);
}

std::string LowerExtFromPath(const std::wstring& path) {
  size_t dot = path.find_last_of(L'.');
  if (dot == std::wstring::npos) return {};
  std::string ext = WideToUtf8(path.substr(dot + 1));
  std::transform(ext.begin(), ext.end(), ext.begin(),
                 [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
  return ext;
}

bool IsSupportedImageExt(const std::string& ext) {
  return ext == "png" || ext == "jpg" || ext == "jpeg" || ext == "webp" ||
         ext == "gif" || ext == "bmp" || ext == "tif" || ext == "tiff";
}

std::string MimeForExt(const std::string& ext) {
  if (ext == "png") return "image/png";
  if (ext == "jpg" || ext == "jpeg") return "image/jpeg";
  if (ext == "webp") return "image/webp";
  if (ext == "gif") return "image/gif";
  if (ext == "bmp") return "image/bmp";
  if (ext == "tif" || ext == "tiff") return "image/tiff";
  return "application/octet-stream";
}

bool ReadFileBounded(const std::wstring& path, std::vector<uint8_t>& out) {
  std::ifstream file(path, std::ios::binary | std::ios::ate);
  if (!file.is_open()) return false;
  std::streamsize size = file.tellg();
  if (size <= 0 || static_cast<size_t>(size) > kMaxQrImageBytes) return false;
  file.seekg(0, std::ios::beg);
  out.resize(static_cast<size_t>(size));
  return file.read(reinterpret_cast<char*>(out.data()), size).good();
}

flutter::EncodableMap MakeImagePayload(const std::vector<uint8_t>& bytes,
                                       const std::string& name,
                                       const std::string& mime) {
  return flutter::EncodableMap{
      {flutter::EncodableValue("bytes"), flutter::EncodableValue(bytes)},
      {flutter::EncodableValue("name"), flutter::EncodableValue(name)},
      {flutter::EncodableValue("mime"), flutter::EncodableValue(mime)},
  };
}

std::optional<flutter::EncodableMap> ReadClipboardImageWin32(HWND hwnd) {
  if (!OpenClipboard(hwnd)) return std::nullopt;
  std::optional<flutter::EncodableMap> result;

  // 1. Registered PNG clipboard format (Snipping Tool / browsers).
  UINT png_fmt = RegisterClipboardFormatW(L"PNG");
  if (png_fmt != 0 && IsClipboardFormatAvailable(png_fmt)) {
    HANDLE h = GetClipboardData(png_fmt);
    if (h) {
      size_t sz = GlobalSize(h);
      void* ptr = GlobalLock(h);
      if (ptr && sz > 0 && sz <= kMaxQrImageBytes) {
        std::vector<uint8_t> bytes(sz);
        std::memcpy(bytes.data(), ptr, sz);
        result = MakeImagePayload(bytes, "clipboard.png", "image/png");
      }
      if (ptr) GlobalUnlock(h);
    }
  }

  // 2. Copied image file (CF_HDROP).
  if (!result && IsClipboardFormatAvailable(CF_HDROP)) {
    HDROP drop = static_cast<HDROP>(GetClipboardData(CF_HDROP));
    if (drop) {
      UINT count = DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
      for (UINT i = 0; i < count; ++i) {
        UINT len = DragQueryFileW(drop, i, nullptr, 0);
        if (len == 0) continue;
        std::wstring path(len + 1, L'\0');
        DragQueryFileW(drop, i, path.data(), len + 1);
        path.resize(len);
        std::string ext = LowerExtFromPath(path);
        if (!IsSupportedImageExt(ext)) continue;
        std::vector<uint8_t> bytes;
        if (ReadFileBounded(path, bytes)) {
          result = MakeImagePayload(bytes, FileNameFromPath(path), MimeForExt(ext));
          break;
        }
      }
    }
  }

  // 3. CF_DIB bitmap wrapped with a 14-byte BITMAPFILEHEADER -> standard BMP.
  if (!result && IsClipboardFormatAvailable(CF_DIB)) {
    HANDLE h = GetClipboardData(CF_DIB);
    if (h) {
      size_t dib_size = GlobalSize(h);
      void* ptr = GlobalLock(h);
      if (ptr && dib_size >= sizeof(BITMAPINFOHEADER) &&
          dib_size + sizeof(BITMAPFILEHEADER) <= kMaxQrImageBytes) {
        const auto* bih = static_cast<const BITMAPINFOHEADER*>(ptr);
        DWORD palette_colors = bih->biClrUsed;
        if (palette_colors == 0 && bih->biBitCount <= 8) {
          palette_colors = 1u << bih->biBitCount;
        }
        DWORD extra_masks = (bih->biCompression == BI_BITFIELDS) ? 12u : 0u;
        DWORD offset = sizeof(BITMAPFILEHEADER) + bih->biSize + extra_masks +
                       palette_colors * sizeof(RGBQUAD);
        BITMAPFILEHEADER bfh{};
        bfh.bfType = 0x4D42;  // 'BM'
        bfh.bfSize = static_cast<DWORD>(sizeof(BITMAPFILEHEADER) + dib_size);
        bfh.bfOffBits = offset;
        std::vector<uint8_t> bmp(sizeof(BITMAPFILEHEADER) + dib_size);
        std::memcpy(bmp.data(), &bfh, sizeof(BITMAPFILEHEADER));
        std::memcpy(bmp.data() + sizeof(BITMAPFILEHEADER), ptr, dib_size);
        result = MakeImagePayload(bmp, "clipboard.bmp", "image/bmp");
      }
      if (ptr) GlobalUnlock(h);
    }
  }

  CloseClipboard();
  return result;
}

}  // namespace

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
  SetupQrInputChannel();
  schedule_widget_channel_ = std::make_unique<ScheduleWidgetChannel>();
  schedule_widget_channel_->Initialize(
      flutter_controller_->engine()->messenger(), GetHandle());
  DragAcceptFiles(GetHandle(), TRUE);
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::SetupQrInputChannel() {
  qr_input_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "grademonitor/qr_input",
          &flutter::StandardMethodCodec::GetInstance());
  qr_input_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const std::string& method = call.method_name();
        if (method == "pickImage") {
          wchar_t buffer[MAX_PATH] = {0};
          OPENFILENAMEW ofn{};
          ofn.lStructSize = sizeof(ofn);
          ofn.hwndOwner = GetHandle();
          ofn.lpstrFilter =
              L"Image Files (*.png;*.jpg;*.jpeg;*.webp;*.gif;*.bmp;*.tif;*.tiff)\0"
              L"*.png;*.jpg;*.jpeg;*.webp;*.gif;*.bmp;*.tif;*.tiff\0All Files\0*.*\0";
          ofn.lpstrFile = buffer;
          ofn.nMaxFile = MAX_PATH;
          ofn.Flags = OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR;
          if (!GetOpenFileNameW(&ofn)) {
            result->Success(flutter::EncodableValue());
            return;
          }
          std::wstring path(buffer);
          std::string ext = LowerExtFromPath(path);
          std::vector<uint8_t> bytes;
          if (!ReadFileBounded(path, bytes)) {
            result->Error("unreadable", "无法读取图片或图片过大");
            return;
          }
          result->Success(flutter::EncodableValue(
              MakeImagePayload(bytes, FileNameFromPath(path), MimeForExt(ext))));
        } else if (method == "readClipboardImage") {
          auto img = ReadClipboardImageWin32(GetHandle());
          if (img) {
            result->Success(flutter::EncodableValue(*img));
          } else {
            result->Success(flutter::EncodableValue());
          }
        } else if (method == "capturePhoto") {
          result->Error("unsupported", "桌面端不支持拍照");
        } else if (method == "setTorch") {
          result->Success(flutter::EncodableValue(false));
        } else {
          result->NotImplemented();
        }
      });
}

void FlutterWindow::HandleDropFiles(HDROP drop) {
  if (!qr_input_channel_ || !drop) return;
  UINT count = DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
  for (UINT i = 0; i < count; ++i) {
    UINT len = DragQueryFileW(drop, i, nullptr, 0);
    if (len == 0) continue;
    std::wstring path(len + 1, L'\0');
    DragQueryFileW(drop, i, path.data(), len + 1);
    path.resize(len);
    std::string ext = LowerExtFromPath(path);
    if (!IsSupportedImageExt(ext)) continue;
    std::vector<uint8_t> bytes;
    if (ReadFileBounded(path, bytes)) {
      qr_input_channel_->InvokeMethod(
          "onFileDropped",
          std::make_unique<flutter::EncodableValue>(MakeImagePayload(
              bytes, FileNameFromPath(path), MimeForExt(ext))));
      break;
    }
  }
  DragFinish(drop);
}

void FlutterWindow::OnDestroy() {
  if (schedule_widget_channel_) {
    schedule_widget_channel_->Shutdown();
    schedule_widget_channel_.reset();
  }
  qr_input_channel_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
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
    case WM_DROPFILES:
      HandleDropFiles(reinterpret_cast<HDROP>(wparam));
      return 0;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
