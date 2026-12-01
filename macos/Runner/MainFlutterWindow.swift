import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController
    // 窗口尺寸：初始 1180×760，最小 940×600（对应原型响应式断点）
    self.setContentSize(NSSize(width: 1180, height: 760))
    self.minSize = NSSize(width: 940, height: 600)
    self.title = "Swallowdesk"
    self.center()

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()
  }
}
