import Cocoa
import FlutterMacOS
import desktop_multi_window

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    useNarrowGamut()
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    registerPlugins(flutterViewController)
    // Device windows run their own engine and need every plugin too.
    FlutterMultiWindowPlugin.setOnWindowCreatedCallback { controller in
      registerPlugins(controller)
    }

    super.awakeFromNib()
  }
}

/// Impeller on Apple silicon draws every window into 64-bit wide-gamut
/// surfaces, twice the memory and bandwidth of 8-bit BGRA, with no setting to
/// opt out. Device screens are sRGB, so answer "no" for every engine.
private func useNarrowGamut() {
  let selector = NSSelectorFromString("enableWideGamut")
  guard let method = class_getInstanceMethod(FlutterDartProject.self, selector) else { return }
  let no: @convention(block) (AnyObject) -> Bool = { _ in false }
  method_setImplementation(method, imp_implementationWithBlock(no))
}

private func registerPlugins(_ controller: FlutterViewController) {
  RegisterGeneratedPlugins(registry: controller)
  SimStreamPlugin.register(
    with: controller.registrar(forPlugin: "SimStreamPlugin"))
  DeviceStreamPlugin.register(
    with: controller.registrar(forPlugin: "DeviceStreamPlugin"))
  SimCameraPlugin.register(
    with: controller.registrar(forPlugin: "SimCameraPlugin"))
  WindowRecorderPlugin.register(
    with: controller.registrar(forPlugin: "WindowRecorderPlugin"))
}
