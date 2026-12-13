import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var cloudFolder: CloudFolder?
  private var documentRender: DocumentRender?
  private var secureClipboardChannel: FlutterMethodChannel?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    cloudFolder = CloudFolder(messenger: flutterViewController.engine.binaryMessenger)
    documentRender = DocumentRender(messenger: flutterViewController.engine.binaryMessenger)
    secureClipboardChannel = MainFlutterWindow.makeSecureClipboardChannel(
      flutterViewController.engine.binaryMessenger)
    windowChannel = makeWindowChannel(flutterViewController.engine.binaryMessenger)

    super.awakeFromNib()
  }

  private var windowChannel: FlutterMethodChannel?
  private var attentionRequest: Int?

  /// `noted/window`, `flash` only (task 6): one dock bounce while an AI question
  /// waits and Noted isn't the active app. Every other method is not
  /// implemented, so `setCaptureExcluded` keeps its swallowed path in Dart.
  private func makeWindowChannel(_ messenger: FlutterBinaryMessenger) -> FlutterMethodChannel {
    let channel = FlutterMethodChannel(name: "noted/window", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "flash" else {
        result(FlutterMethodNotImplemented)
        return
      }
      let args = call.arguments as? [String: Any]
      let on = args?["on"] as? Bool ?? false
      if on {
        // AppKit cancels a request when the app becomes active, and the id then
        // means nothing: cancel whatever we hold and ask again each time.
        if let id = self?.attentionRequest {
          NSApp.cancelUserAttentionRequest(id)
          self?.attentionRequest = nil
        }
        if !NSApp.isActive {
          self?.attentionRequest = NSApp.requestUserAttention(.informationalRequest)
        }
      } else if let id = self?.attentionRequest {
        NSApp.cancelUserAttentionRequest(id)
        self?.attentionRequest = nil
      }
      result(nil)
    }
    return channel
  }

  /// `noted/secure_clipboard` (0010): a copy from an encrypted box is marked
  /// concealed and transient (nspasteboard.org), so clipboard managers and
  /// history leave it out. Dart recognizes its own copy by a hash.
  private static func makeSecureClipboardChannel(_ messenger: FlutterBinaryMessenger)
    -> FlutterMethodChannel
  {
    let channel = FlutterMethodChannel(name: "noted/secure_clipboard", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      let board = NSPasteboard.general
      switch call.method {
      case "copy":
        guard let args = call.arguments as? [String: Any], let text = args["text"] as? String else {
          result(FlutterError(code: "bad_args", message: "Expected {text}.", details: nil))
          return
        }
        let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
        let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
        board.clearContents()
        board.declareTypes([.string, concealed, transient], owner: nil)
        board.setString(text, forType: .string)
        board.setString("", forType: concealed)
        board.setString("", forType: transient)
        // The change count right after our own write.
        result(board.changeCount)
      case "clear":
        // {sequence: Int}, the count returned by "copy": clears only while the
        // pasteboard is unchanged since, and returns whether it did. The
        // changeCount check and clearContents are two steps, not atomic (a
        // known limit, with a much smaller window than the Dart-side read).
        guard let args = call.arguments as? [String: Any], let sequence = args["sequence"] as? Int else {
          result(FlutterError(code: "bad_args", message: "Expected {sequence}.", details: nil))
          return
        }
        if board.changeCount == sequence {
          board.clearContents()
          result(true)
        } else {
          result(false)
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    return channel
  }
}
