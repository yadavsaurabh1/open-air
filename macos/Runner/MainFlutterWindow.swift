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
      case "icon": return result(Self.icon(call.arguments as? String ?? ""))
      default: return result(FlutterMethodNotImplemented)
      }
      result(nil)
    }
    self.channel = channel

    super.awakeFromNib()
  }

  // A program's icon as a small PNG, from its bundle path or, failing that, its name in Applications.
  static func icon(_ app: String) -> FlutterStandardTypedData? {
    let path = app.hasPrefix("/") ? app : "/Applications/\(app).app"
    guard FileManager.default.fileExists(atPath: path) else { return nil }
    let side = 64
    guard let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
    else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSWorkspace.shared.icon(forFile: path).draw(in: NSRect(x: 0, y: 0, width: side, height: side))
    NSGraphicsContext.restoreGraphicsState()
    guard let png = rep.representation(using: .png, properties: [:]) else { return nil }
    return FlutterStandardTypedData(bytes: png)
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
