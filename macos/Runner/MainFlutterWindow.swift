import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController
    // 窗口尺寸：初始 1180×760，最小 960×640（2026-12-03 三端对齐：
    // 最小尺寸对齐 Dart 侧 minimumSize，初始尺寸/位置由 Dart WindowOptions 统一管理）
    self.setContentSize(NSSize(width: 1180, height: 760))
    self.minSize = NSSize(width: 960, height: 640)
    self.title = "Swallowdesk"
    self.center()

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()
  }
}
