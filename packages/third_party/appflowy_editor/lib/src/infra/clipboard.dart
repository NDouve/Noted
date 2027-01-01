import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class AppFlowyClipboardData {
  const AppFlowyClipboardData({
    this.text,
    this.html,
  });
  final String? text;
  final String? html;
}

class AppFlowyClipboard {
  static AppFlowyClipboardData? _mockData;

  @visibleForTesting
  static String? lastText;

  static Future<void> setData({
    String? text,
    String? html,
  }) async {
    if (text == null) {
      return;
    }

    // Noted patch: [lastText] is no longer set. It was a static that kept the
    // last text copied (decrypted text, in an encrypted box) for the app's life.
    return Clipboard.setData(
      ClipboardData(
        text: text,
      ),
    );
  }

  /// Noted patch: puts [text] on the clipboard, and says whether the clipboard
  /// has it whole (another program can hold it). A cut deletes only then.
  static Future<bool> put(String text) async {
    try {
      await setData(text: text);
      // Flutter's macOS side says that it wrote also when it couldn't.
      if (defaultTargetPlatform == TargetPlatform.macOS &&
          (await getData()).text != text) {
        return false;
      }
    } on Object {
      return false;
    }

    return holdsWhole(text);
  }

  /// Noted patch: whether the system clipboard can hold [text] whole: no U+0000
  /// (it ends a Windows clipboard text) and no lone surrogate (it becomes U+FFFD
  /// on the platform channel).
  static bool holdsWhole(String text) {
    final units = text.codeUnits;
    for (var i = 0; i < units.length; i++) {
      final u = units[i];
      if (u == 0) return false;
      if (u >= 0xD800 && u <= 0xDBFF) {
        if (i + 1 >= units.length ||
            units[i + 1] < 0xDC00 ||
            units[i + 1] > 0xDFFF) {
          return false;
        }
        i++;
      } else if (u >= 0xDC00 && u <= 0xDFFF) {
        return false;
      }
    }

    return true;
  }

  static Future<AppFlowyClipboardData> getData() async {
    if (_mockData != null) {
      return _mockData!;
    }

    final data = await Clipboard.getData(Clipboard.kTextPlain);

    return AppFlowyClipboardData(
      text: data?.text,
    );
  }

  @visibleForTesting
  static void mockSetData(AppFlowyClipboardData? data) {
    _mockData = data;
  }
}
