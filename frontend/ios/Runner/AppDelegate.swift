import Flutter
import QuickLook
import Security
import UIKit
import UserNotifications

/// 原生 iOS 能力桥（`com.grademonitor.app/ios_platform`）。
///
/// 仅暴露本应用需要的通用密码项读写与 Quick Look PDF 预览；不申请共享钥匙串组、
/// 后台模式或推送 entitlement。Keychain 条目统一使用
/// `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`，不随备份迁移。
final class IosPlatformBridge: NSObject, QLPreviewControllerDataSource {
  static let channelName = "com.grademonitor.app/ios_platform"
  private static let keychainService = "GradeMonitor"

  private static var previewURL: URL?
  private static var previewController: QLPreviewController?
  private static var previewDataSource: IosPlatformBridge?

  static func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: channelName, binaryMessenger: messenger)
    let bridge = IosPlatformBridge()
    channel.setMethodCallHandler { call, result in
      bridge.handle(call, result: result)
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "secureGetAll":
      guard let keys = args["keys"] as? [String] else {
        result(FlutterError(code: "bad_args", message: "缺少 keys", details: nil))
        return
      }
      var items: [String: String] = [:]
      for key in keys {
        switch readItem(account: key) {
        case .success(let value):
          if let value = value { items[key] = value }
        case .notFound:
          continue
        case .locked:
          result(FlutterError(code: "keychain_locked", message: "钥匙串暂时不可用", details: key))
          return
        case .failure(let status, let message):
          result(FlutterError(code: status == errSecAuthFailed ? "keychain_denied" : "keychain_error",
                              message: message, details: Int(status)))
          return
        }
      }
      result(items)
    case "securePut":
      guard let key = args["key"] as? String, let value = args["value"] as? String else {
        result(FlutterError(code: "bad_args", message: "缺少 key/value", details: nil))
        return
      }
      if key.isEmpty {
        result(false)
        return
      }
      do {
        try writeItem(account: key, value: value)
        result(true)
      } catch let error as KeychainError {
        result(FlutterError(code: error.code, message: error.message, details: Int(error.status)))
      } catch {
        result(FlutterError(code: "keychain_error", message: "写入钥匙串失败", details: nil))
      }
    case "secureDelete":
      guard let key = args["key"] as? String else {
        result(FlutterError(code: "bad_args", message: "缺少 key", details: nil))
        return
      }
      let status = SecItemDelete(baseQuery(account: key) as CFDictionary)
      if status == errSecSuccess || status == errSecItemNotFound {
        result(true)
      } else {
        result(FlutterError(code: "keychain_error", message: "删除钥匙串条目失败", details: Int(status)))
      }
    case "secureGetOrCreateAcademicCacheKey":
      let allowCreate = args["allowCreate"] as? Bool ?? false
      let account = "secret_academic-cache-key-v1"
      switch readItem(account: account) {
      case .success(let value):
        result(value)
      case .notFound:
        if !allowCreate {
          result(nil)
          return
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        let randomStatus = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if randomStatus != errSecSuccess {
          result(FlutterError(code: "random_failed", message: "无法生成缓存密钥", details: Int(randomStatus)))
          return
        }
        let encoded = Data(bytes).base64EncodedString()
        do {
          try writeItem(account: account, value: encoded)
          result(encoded)
        } catch let error as KeychainError {
          result(FlutterError(code: error.code, message: error.message, details: Int(error.status)))
        } catch {
          result(FlutterError(code: "keychain_error", message: "保存缓存密钥失败", details: nil))
        }
      case .locked:
        result(FlutterError(code: "keychain_locked", message: "钥匙串暂时不可用", details: nil))
      case .failure(let status, let message):
        result(FlutterError(code: "keychain_error", message: message, details: Int(status)))
      }
    case "openPdfBytes":
      guard let fileName = args["fileName"] as? String,
            let typedData = args["bytes"] as? FlutterStandardTypedData else {
        result(false)
        return
      }
      openPdf(fileName: fileName, data: typedData.data, result: result)
    case "getAppSupportDir", "getTempDir":
      // 目录统一由 Dart 侧 path_provider 解析；保留方法避免旧调用静默失败。
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - Keychain

  private enum KeychainError: Error {
    case status(OSStatus, String)
    var status: OSStatus { if case .status(let s, _) = self { return s }; return errSecInternalError }
    var code: String { status == errSecAuthFailed ? "keychain_denied" : "keychain_error" }
    var message: String { if case .status(_, let m) = self { return m }; return "钥匙串操作失败" }
  }

  private enum ReadResult {
    case success(String?)
    case notFound
    case locked
    case failure(OSStatus, String)
  }

  private func baseQuery(account: String) -> [String: Any] {
    return [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: Self.keychainService,
      kSecAttrAccount as String: account,
    ]
  }

  private func readItem(account: String) -> ReadResult {
    var query = baseQuery(account: account)
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    switch status {
    case errSecSuccess:
      guard let data = item as? Data,
            let text = String(data: data, encoding: .utf8) else {
        return .failure(errSecDecode, "钥匙串条目无法解码")
      }
      return .success(text.isEmpty ? nil : text)
    case errSecItemNotFound:
      return .notFound
    case errSecInteractionNotAllowed, errSecNotAvailable:
      return .locked
    default:
      return .failure(status, "读取钥匙串失败")
    }
  }

  private func writeItem(account: String, value: String) throws {
    guard let data = value.data(using: .utf8) else {
      throw KeychainError.status(errSecParam, "无效的文本编码")
    }
    let query = baseQuery(account: account)
    let update: [String: Any] = [kSecValueData as String: data]
    var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
    if status == errSecItemNotFound {
      var add = query
      add[kSecValueData as String] = data
      add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      status = SecItemAdd(add as CFDictionary, nil)
    }
    if status != errSecSuccess {
      let code: String
      switch status {
      case errSecInteractionNotAllowed, errSecNotAvailable:
        code = "keychain_locked"
      case errSecAuthFailed:
        code = "keychain_denied"
      default:
        code = "keychain_error"
      }
      throw KeychainError.status(status, code == "keychain_locked" ? "设备锁定时无法写入钥匙串" : "写入钥匙串失败")
    }
  }

  // MARK: - Quick Look PDF

  private func openPdf(fileName: String, data: Data, result: @escaping FlutterResult) {
    let safeName = (fileName as NSString).lastPathComponent
    let base = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
      .appendingPathComponent("GradeMonitorPreview", isDirectory: true)
    let target = base.appendingPathComponent(safeName.isEmpty ? "curriculum.pdf" : safeName)
    do {
      try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
      try data.write(to: target, options: .atomic)
    } catch {
      result(false)
      return
    }
    DispatchQueue.main.async {
      guard let controller = Self.topViewController() else {
        result(false)
        return
      }
      let preview = QLPreviewController()
      let source = IosPlatformBridge()
      preview.dataSource = source
      Self.previewURL = target
      Self.previewDataSource = source
      Self.previewController = preview
      controller.present(preview, animated: true) {
        result(true)
      }
    }
  }

  static func topViewController() -> UIViewController? {
    let window = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }
      .first(where: { $0.isKeyWindow })
      ?? UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .flatMap { $0.windows }
        .first
    var top = window?.rootViewController
    while let presented = top?.presentedViewController {
      top = presented
    }
    return top
  }

  func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
    return Self.previewURL == nil ? 0 : 1
  }

  func previewController(_ controller: QLPreviewController,
                         previewItemAt index: Int) -> QLPreviewItem {
    return Self.previewURL! as NSURL
  }
}


/// 二维码图片输入桥（`grademonitor/qr_input`）：相册选图、拍照、剪贴板图片。
/// 实时相机预览在 iOS 端暂不启用；用户仍可通过相册/拍照选择二维码图片。
final class IosQrBridge: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
  static let channelName = "grademonitor/qr_input"
  private static var retained: IosQrBridge?

  private var pendingResult: FlutterResult?

  static func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: channelName, binaryMessenger: messenger)
    let bridge = IosQrBridge()
    retained = bridge
    channel.setMethodCallHandler { call, result in
      bridge.handle(call, result: result)
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "pickImage":
      presentPicker(sourceType: .photoLibrary, result: result)
    case "capturePhoto":
      guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
        result(FlutterError(code: "noCamera", message: "未检测到可用相机", details: nil))
        return
      }
      presentPicker(sourceType: .camera, result: result)
    case "readClipboardImage":
      guard let image = UIPasteboard.general.image,
            let data = image.jpegData(compressionQuality: 0.92) else {
        result(FlutterError(code: "unreadable", message: "剪贴板中没有图片", details: nil))
        return
      }
      result([
        "bytes": FlutterStandardTypedData(bytes: data),
        "name": "clipboard.jpg",
        "mime": "image/jpeg",
      ])
    case "setTorch":
      result(false)
    case "startCameraPreview":
      result(FlutterError(code: "unsupported", message: "iOS 暂不支持实时相机预览，请使用相册或拍照", details: nil))
    case "acquireCameraFrame":
      result(nil)
    case "stopCameraPreview":
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func presentPicker(sourceType: UIImagePickerController.SourceType, result: @escaping FlutterResult) {
    guard pendingResult == nil else {
      result(FlutterError(code: "busy", message: "图片选择器正在使用中", details: nil))
      return
    }
    guard UIImagePickerController.isSourceTypeAvailable(sourceType) else {
      result(FlutterError(code: "unsupported", message: "当前设备不支持该图片来源", details: nil))
      return
    }
    DispatchQueue.main.async {
      guard let top = IosPlatformBridge.topViewController() else {
        result(FlutterError(code: "unavailable", message: "无法打开图片选择器", details: nil))
        return
      }
      self.pendingResult = result
      let picker = UIImagePickerController()
      picker.sourceType = sourceType
      picker.delegate = self
      picker.allowsEditing = false
      top.present(picker, animated: true)
    }
  }

  func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
    picker.dismiss(animated: true) {
      let callback = self.pendingResult
      self.pendingResult = nil
      callback?(nil)
    }
  }

  func imagePickerController(_ picker: UIImagePickerController,
                             didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
    let image = (info[.originalImage] as? UIImage)
    let data = image?.jpegData(compressionQuality: 0.92)
    picker.dismiss(animated: true) {
      let callback = self.pendingResult
      self.pendingResult = nil
      if let data = data, !data.isEmpty {
        callback?([
          "bytes": FlutterStandardTypedData(bytes: data),
          "name": "qr_image.jpg",
          "mime": "image/jpeg",
        ])
      } else {
        callback?(FlutterError(code: "unreadable", message: "无法读取所选图片", details: nil))
      }
    }
  }
}

/// iOS 26+/27+ 原生液态玻璃底栏 PlatformView（`com.grademonitor.app/ios_tab_bar`）。
final class IosLiquidTabBarFactory: NSObject, FlutterPlatformViewFactory {
  static let viewType = "com.grademonitor.app/ios_tab_bar"
  private let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    return FlutterStandardMessageCodec.sharedInstance()
  }

  func create(withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?) -> FlutterPlatformView {
    return IosLiquidTabBarView(frame: frame, viewId: viewId, args: args, messenger: messenger)
  }
}

final class IosLiquidTabBarView: NSObject, FlutterPlatformView, UITabBarDelegate {
  private let container = UIView()
  private let tabBar = UITabBar()
  private let channel: FlutterMethodChannel
  private var itemIds: [String] = []

  init(frame: CGRect, viewId: Int64, args: Any?, messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(
      name: "\(IosLiquidTabBarFactory.viewType)_\(viewId)",
      binaryMessenger: messenger
    )
    super.init()
    container.frame = frame
    container.backgroundColor = .clear
    container.isOpaque = false

    tabBar.delegate = self
    tabBar.isTranslucent = true
    tabBar.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(tabBar)
    NSLayoutConstraint.activate([
      tabBar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      tabBar.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      tabBar.bottomAnchor.constraint(equalTo: container.bottomAnchor),
    ])

    if #available(iOS 26.0, *) {
      // iOS 26+（含 iOS 27 及更高版本）原生 Liquid Glass 材质与动态折射效果
      let appearance = UITabBarAppearance()
      appearance.configureWithDefaultBackground()
      tabBar.standardAppearance = appearance
      tabBar.scrollEdgeAppearance = appearance
    }

    if let dict = args as? [String: Any] {
      applyItems(dict)
    }

    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      let dict = call.arguments as? [String: Any] ?? [:]
      switch call.method {
      case "update":
        self.applyItems(dict)
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  func view() -> UIView {
    return container
  }

  private func applyItems(_ dict: [String: Any]) {
    let rawItems = dict["items"] as? [[String: Any]] ?? []
    let selectedId = dict["selectedId"] as? String ?? ""
    let newIds = rawItems.enumerated().map { idx, item in
      item["id"] as? String ?? "\(idx)"
    }
    if newIds != itemIds {
      var built: [UITabBarItem] = []
      for (idx, item) in rawItems.enumerated() {
        let label = item["label"] as? String ?? ""
        let symbol = item["symbol"] as? String ?? "square.grid.2x2"
        let selectedSymbol = item["selectedSymbol"] as? String ?? symbol
        let barItem = UITabBarItem(
          title: label,
          image: UIImage(systemName: symbol),
          selectedImage: UIImage(systemName: selectedSymbol)
        )
        barItem.tag = idx
        built.append(barItem)
      }
      itemIds = newIds
      tabBar.items = built
    }
    if let selIdx = itemIds.firstIndex(of: selectedId),
       let currentItems = tabBar.items,
       selIdx < currentItems.count,
       tabBar.selectedItem !== currentItems[selIdx] {
      tabBar.selectedItem = currentItems[selIdx]
    }
  }

  func tabBar(_ tabBar: UITabBar, didSelect item: UITabBarItem) {
    let idx = item.tag
    guard idx >= 0 && idx < itemIds.count else { return }
    channel.invokeMethod("onSelect", arguments: itemIds[idx])
  }
}

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    if #available(iOS 10.0, *) {
      UNUserNotificationCenter.current().delegate = self
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    IosPlatformBridge.register(with: engineBridge.applicationRegistrar.messenger())
    IosQrBridge.register(with: engineBridge.applicationRegistrar.messenger())
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "IosLiquidTabBarPlugin") {
      registrar.register(
        IosLiquidTabBarFactory(messenger: registrar.messenger()),
        withId: IosLiquidTabBarFactory.viewType
      )
    }
  }
}
