import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var cloudFolder: CloudFolder?
  private var documentRender: DocumentRender?
  private var windowChannel: FlutterMethodChannel?
  private var secureClipboardChannel: FlutterMethodChannel?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NotedCloudFolder") {
      cloudFolder = CloudFolder(messenger: registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NotedDocumentRender") {
      documentRender = DocumentRender(messenger: registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NotedPrivacy") {
      PrivacyCover.install()
      windowChannel = makeWindowChannel(registrar.messenger())
      secureClipboardChannel = makeSecureClipboardChannel(registrar.messenger())
    }
  }

  /// `noted/window`: `setCaptureExcluded` arms the app-switcher cover while an
  /// encrypted box is unlocked.
  private func makeWindowChannel(_ messenger: FlutterBinaryMessenger) -> FlutterMethodChannel {
    let channel = FlutterMethodChannel(name: "noted/window", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "setCaptureExcluded" else {
        result(FlutterMethodNotImplemented)
        return
      }
      let args = call.arguments as? [String: Any]
      PrivacyCover.armed = (args?["excluded"] as? Bool) ?? false
      result(nil)
    }
    return channel
  }

  /// `noted/secure_clipboard` (0010): a copy from an encrypted box is local to
  /// this device (no Universal Clipboard) and expires; it is recognized by the
  /// pasteboard's change count, so the clipboard is never read.
  private func makeSecureClipboardChannel(_ messenger: FlutterBinaryMessenger) -> FlutterMethodChannel {
    let channel = FlutterMethodChannel(name: "noted/secure_clipboard", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      let board = UIPasteboard.general
      switch call.method {
      case "copy":
        guard let args = call.arguments as? [String: Any], let text = args["text"] as? String else {
          result(FlutterError(code: "bad_args", message: "Expected {text}.", details: nil))
          return
        }
        let seconds = (args["seconds"] as? Int) ?? 30
        board.setItems(
          [["public.utf8-plain-text": text]],
          options: [
            .localOnly: true,
            .expirationDate: Date().addingTimeInterval(TimeInterval(seconds)),
          ]
        )
        result(board.changeCount)
      case "changeCount":
        result(board.changeCount)
      case "clear":
        board.items = []
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    return channel
  }
}
