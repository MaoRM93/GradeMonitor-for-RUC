import Cocoa
import FlutterMacOS

// Decorative only. AppKit must route all mouse events to Flutter or the title bar.
private final class SidebarBackdrop: NSVisualEffectView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override var acceptsFirstResponder: Bool { false }
  override var mouseDownCanMoveWindow: Bool { false }
}

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    isOpaque = false
    backgroundColor = .clear
    flutterViewController.backgroundColor = .clear
    styleMask.insert(.fullSizeContentView)
    titlebarAppearsTransparent = true
    isMovableByWindowBackground = false
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()

    // Keep Flutter as the content controller for plugin registration.
    // Only the transparent desktop rail exposes the system material.
    if let content = contentView, let host = content.superview {
      // The content layout rect can exclude the traffic-light strip.
      let glass = SidebarBackdrop(frame: host.bounds)
      glass.setAccessibilityElement(false)
      glass.material = .sidebar
      glass.blendingMode = .behindWindow
      glass.state = .active
      glass.autoresizingMask = [.width, .height]
      host.addSubview(glass, positioned: .below, relativeTo: content)
    }
  }
}
