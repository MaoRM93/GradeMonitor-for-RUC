import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    styleMask.insert(.fullSizeContentView)
    titlebarAppearsTransparent = true
    isMovableByWindowBackground = false
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    QrInputBridge.register(messenger: flutterViewController.engine.binaryMessenger, window: self)
    ScheduleWidgetChannel.register(messenger: flutterViewController.engine.binaryMessenger)
    registerForDraggedTypes([.fileURL])

    super.awakeFromNib()
  }

  func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    guard let urls = sender.draggingPasteboard.readObjects(
      forClasses: [NSURL.self],
      options: [.urlReadingFileURLsOnly: true]
    ) as? [URL], urls.contains(where: { QrInputBridge.isSupportedImageUrl($0) }) else {
      return []
    }
    return .copy
  }

  func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    guard let urls = sender.draggingPasteboard.readObjects(
      forClasses: [NSURL.self],
      options: [.urlReadingFileURLsOnly: true]
    ) as? [URL] else {
      return false
    }
    return QrInputBridge.handleDrop(urls: urls)
  }
}
