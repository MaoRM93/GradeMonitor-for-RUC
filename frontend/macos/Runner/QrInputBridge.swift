import AppKit
import FlutterMacOS
import UniformTypeIdentifiers

/// 原生二维码图片输入桥。纯静态辅助类，由 MainFlutterWindow 在 awakeFromNib /
/// viewDidLoad 之后调用 `QrInputBridge.register(messenger: flutterViewController.engine.binaryMessenger)`。
///
/// 通道：grademonitor/qr_input
/// - pickImage: 打开 NSOpenPanel 选单张 PNG/JPEG/WebP/GIF/BMP 图片，返回 {bytes,name,mime} 或 nil
/// - readClipboardImage: 读取 NSPasteboard 中图片数据，返回 {bytes,name,mime} 或 nil
/// - capturePhoto: 桌面不支持，返回 FlutterError(code: unsupported)
/// - setTorch: 桌面不支持，返回 false
/// - registerDragHandler: 注册窗口文件拖入监听；拖入后可解码的图片会通过
///   同一通道的 `onFileDropped` 回调（参数 {bytes,name,mime}）通知 Dart。
@objc public final class QrInputBridge: NSObject {
  public static let channelName = "grademonitor/qr_input"
  private static let maxImageBytes = 24 * 1024 * 1024
  private static let supportedExtensions: Set<String> = [
    "png", "jpg", "jpeg", "webp", "gif", "bmp", "tif", "tiff"
  ]
  private static var channel: FlutterMethodChannel?
  private static weak var registeredWindow: NSWindow?

  public static func register(messenger: FlutterBinaryMessenger, window: NSWindow? = nil) {
    registeredWindow = window
    let ch = FlutterMethodChannel(name: channelName, binaryMessenger: messenger)
    channel = ch
    ch.setMethodCallHandler { call, result in
      switch call.method {
      case "pickImage":
        pickImage(result: result)
      case "readClipboardImage":
        readClipboardImageAsync(result: result)
      case "capturePhoto":
        result(FlutterError(code: "unsupported", message: "桌面端不支持拍照", details: nil))
      case "setTorch":
        result(false)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  public static func isSupportedImageUrl(_ url: URL) -> Bool {
    guard url.isFileURL else { return false }
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
      return false
    }
    return supportedExtensions.contains(url.pathExtension.lowercased())
  }

  /// 由 MainFlutterWindow.draggingEntered / performDragOperation 转发。
  /// 返回 true 表示已接受图片文件并异步读入后经 onFileDropped 发回 Dart。
  @available(macOS 10.13, *)
  @discardableResult
  public static func handleDrop(urls: [URL]) -> Bool {
    guard let url = urls.first(where: { isSupportedImageUrl($0) }) else { return false }
    DispatchQueue.global(qos: .userInitiated).async {
      guard let data = readBoundedImage(url: url) else { return }
      let ext = url.pathExtension.lowercased()
      let payload: [String: Any] = [
        "bytes": FlutterStandardTypedData(bytes: data),
        "name": url.lastPathComponent,
        "mime": mimeFor(ext: ext),
      ]
      DispatchQueue.main.async {
        channel?.invokeMethod("onFileDropped", arguments: payload)
      }
    }
    return true
  }

  private static func readBoundedImage(url: URL) -> Data? {
    guard isSupportedImageUrl(url) else { return nil }
    if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
       let size = values.fileSize, size > maxImageBytes {
      return nil
    }
    guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
          !data.isEmpty, data.count <= maxImageBytes else {
      return nil
    }
    return data
  }

  private static func pickImage(result: @escaping FlutterResult) {
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    panel.title = "选择二维码图片"
    panel.prompt = "选择"
    if #available(macOS 11.0, *) {
      panel.allowedContentTypes = [.png, .jpeg, .webP, .gif, .bmp, .tiff]
    } else {
      panel.allowedFileTypes = ["png", "jpg", "jpeg", "webp", "gif", "bmp", "tiff"]
    }
    if let window = registeredWindow ?? NSApp.windows.first(where: { $0.isVisible }) {
      panel.beginSheetModal(for: window) { response in
        if response == .OK, let url = panel.url {
          self.readAndReply(url: url, result: result)
        } else {
          result(nil)
        }
      }
    } else {
      let response = panel.runModal()
      if response == .OK, let url = panel.url {
        self.readAndReply(url: url, result: result)
      } else {
        result(nil)
      }
    }
  }

  private static func readAndReply(url: URL, result: @escaping FlutterResult) {
    DispatchQueue.global(qos: .userInitiated).async {
      guard let data = readBoundedImage(url: url) else {
        DispatchQueue.main.async {
          result(FlutterError(code: "unreadable", message: "无法读取图片或图片过大", details: nil))
        }
        return
      }
      let ext = url.pathExtension.lowercased()
      DispatchQueue.main.async {
        result(["bytes": FlutterStandardTypedData(bytes: data), "name": url.lastPathComponent, "mime": mimeFor(ext: ext)])
      }
    }
  }

  private static func readClipboardImageAsync(result: @escaping FlutterResult) {
    let pb = NSPasteboard.general
    // 1. 优先直接取 PNG 数据。
    if let data = pb.data(forType: .png), !data.isEmpty, data.count <= maxImageBytes {
      result(["bytes": FlutterStandardTypedData(bytes: data), "name": "clipboard.png", "mime": "image/png"])
      return
    }
    // 2. Finder 拷贝的图片文件 URL（异步限容读取，忽略非图片文件如 DMG/视频）。
    if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
       let url = urls.first(where: { isSupportedImageUrl($0) }) {
      readAndReply(url: url, result: result)
      return
    }
    // 3. 剪贴板 TIFF / NSImage：统一转为 PNG，避免把未压缩 TIFF 错标为 image/png。
    let tiffData = pb.data(forType: .tiff) ?? NSImage(pasteboard: pb)?.tiffRepresentation
    if let tiff = tiffData, !tiff.isEmpty {
      DispatchQueue.global(qos: .userInitiated).async {
        let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        DispatchQueue.main.async {
          if let png = png, !png.isEmpty, png.count <= maxImageBytes {
            result(["bytes": FlutterStandardTypedData(bytes: png), "name": "clipboard.png", "mime": "image/png"])
          } else {
            result(nil)
          }
        }
      }
      return
    }
    result(nil)
  }

  static func mimeFor(ext: String) -> String {
    switch ext {
    case "png": return "image/png"
    case "jpg", "jpeg": return "image/jpeg"
    case "webp": return "image/webp"
    case "gif": return "image/gif"
    case "bmp": return "image/bmp"
    case "tif", "tiff": return "image/tiff"
    default: return "application/octet-stream"
    }
  }
}
