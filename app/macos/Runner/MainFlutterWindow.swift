import Cocoa
import CommonCrypto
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

  /// The SHA-256 of [text] as UTF-8 (the digest Dart keeps of its own copy).
  private static func sha256(_ text: String) -> Data {
    var hash = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
    let bytes = Array(text.utf8)
    CC_SHA256(bytes, CC_LONG(bytes.count), &hash)
    return Data(hash)
  }

  /// `noted/secure_clipboard` (0010): a copy from an encrypted box is marked
  /// concealed and transient (nspasteboard.org), so clipboard managers and
  /// history leave it out. The pasteboard's change count and a hash of its text
  /// recognize the copy, natively: Dart never reads the pasteboard.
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
        // The count that belongs to this declaration (not the one read after:
        // another app may have taken the pasteboard in between).
        let declared = board.declareTypes([.string, concealed, transient], owner: nil)
        guard board.setString(text, forType: .string) else {
          // The write failed: the copy is refused, and what is ours of it goes
          // (only while nothing else has written since).
          if board.changeCount == declared { board.clearContents() }
          result(FlutterError(code: "clipboard_busy", message: "The pasteboard refused the text.", details: nil))
          return
        }
        board.setString("", forType: concealed)
        board.setString("", forType: transient)
        // The change count of our own declaration (setString does not change it),
        // so another app's later write can never be mistaken for ours.
        result(declared)
      case "clearIfOurs":
        // {digest: bytes (SHA-256 of the copied text), sequence: Int}, the count
        // returned by "copy": clears only while the pasteboard is unchanged since
        // and its text still has the digest, and answers a code, never text: 0
        // cleared, 1 not ours. The checks and clearContents are steps, not one
        // atomic action (a known limit, with a much smaller window than a
        // Dart-side read).
        guard let args = call.arguments as? [String: Any],
          let sequence = args["sequence"] as? Int,
          let digest = args["digest"] as? FlutterStandardTypedData
        else {
          result(FlutterError(code: "bad_args", message: "Expected {digest, sequence}.", details: nil))
          return
        }
        // Not ours only on evidence of replacement (another count, another
        // digest). A pasteboard that is still ours by count but can't be read
        // is an error that Dart retries, never "not ours" (R-4).
        if board.changeCount != sequence {
          result(1)
        } else if let held = board.string(forType: .string) {
          // The count is checked again right before the clear: reading and
          // hashing the text came after the first check (R-3).
          if MainFlutterWindow.sha256(held) == digest.data && board.changeCount == sequence {
            board.clearContents()
            result(0)
          } else {
            result(1)
          }
        } else {
          result(FlutterError(code: "clipboard_unreadable", message: "The pasteboard text could not be read.", details: nil))
        }
      case "changeCount":
        result(board.changeCount)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    return channel
  }
}
