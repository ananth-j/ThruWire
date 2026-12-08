import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var nativeMirror: NativeMirrorPlugin?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    nativeMirror = NativeMirrorPlugin(
      registrar: flutterViewController.registrar(forPlugin: "NativeMirrorPlugin"))

    super.awakeFromNib()
  }
}
