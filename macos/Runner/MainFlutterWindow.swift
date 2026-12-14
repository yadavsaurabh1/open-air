import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var channel: FlutterMethodChannel?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    let channel = FlutterMethodChannel(name: "openair/mac", binaryMessenger: flutterViewController.engine.binaryMessenger)
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "show": self?.showWindow()
      case "hide": self?.hideToMenuBar()
      default: return result(FlutterMethodNotImplemented)
      }
      result(nil)
    }
    self.channel = channel

    super.awakeFromNib()
  }

  // Closing hides the window; OpenAir stays in the menu bar. Quitting exits the process instead.
  override func performClose(_ sender: Any?) {
    hideToMenuBar()
  }

  override func close() {
    hideToMenuBar()
  }

  @IBAction func openSettings(_ sender: Any?) {
    showWindow()
    channel?.invokeMethod("settings", arguments: nil)
  }

  func hideToMenuBar() {
    orderOut(nil)
    NSApp.setActivationPolicy(.accessory)
    channel?.invokeMethod("hidden", arguments: nil)
  }

  func showWindow() {
    NSApp.setActivationPolicy(.regular)
    makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    channel?.invokeMethod("shown", arguments: nil)
  }
}
