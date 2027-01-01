// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

part of 'sheet_box_view.dart';

/// The modifier keys as they were when a key was held back.
final class _HeldKeys extends HardwareKeyboard {
  _HeldKeys(HardwareKeyboard keys)
    : isShiftPressed = keys.isShiftPressed,
      isControlPressed = keys.isControlPressed,
      isMetaPressed = keys.isMetaPressed,
      isAltPressed = keys.isAltPressed;

  @override
  final bool isShiftPressed, isControlPressed, isMetaPressed, isAltPressed;
}

/// The keys that wait for a clipboard call, as long as [lasts]: until the draft
/// or the name it is for ends.
final class _Held {
  _Held(this.lasts);

  final bool Function() lasts;
  final List<(KeyEvent, _HeldKeys)> keys = [];
}

/// Copy, Cut and Paste for a field that hasn't got the keyboard yet.
extension _FieldClipboard on SheetBoxViewState {
  // Whether keys still wait. A call whose draft or name has ended holds none.
  bool get _holding {
    if (_waiting?.lasts() == false) _waiting = null;
    return _waiting != null;
  }

  KeyEventResult _hold(KeyEvent event) {
    _waiting!.keys.add((event, _HeldKeys(HardwareKeyboard.instance)));
    return KeyEventResult.handled;
  }

  // Does [key] in [field]. The keys that follow wait for the clipboard, so that
  // Enter takes what was pasted. A draft or a name that ended meanwhile gets
  // neither the text nor the keys that waited.
  Future<void> _fieldClipboard(TextEditingController field, LogicalKeyboardKey key) async {
    final draft = _draft, name = _name.sheet, renames = _name._renames, value = field.value;
    final selection = value.selection;
    bool lasts() => mounted && identical(_draft, draft) && _name.sheet == name && _name._renames == renames;
    final held = _waiting = _Held(lasts);
    // Sync may have given an untouched name another one.
    bool unchanged() => lasts() && field.text == value.text;
    void replace(String by) => field.value = TextEditingValue(
      text: value.text.replaceRange(selection.start, selection.end, by),
      selection: TextSelection.collapsed(offset: selection.start + by.length),
    );
    try {
      if (key == LogicalKeyboardKey.keyV) {
        var pasted = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
        // A name is one line, as its field makes it.
        if (identical(field, _name.text)) pasted = pasted?.replaceAll(RegExp(r'[\r\n]'), '');
        if (pasted != null && unchanged()) replace(pasted);
      } else if (!selection.isCollapsed) {
        await Clipboard.setData(ClipboardData(text: selection.textInside(value.text)));
        // Cut only what the clipboard took.
        if (key == LogicalKeyboardKey.keyX && unchanged()) replace('');
      }
    } on PlatformException catch (e) {
      debugPrint('Noted: the clipboard failed: ${e.code}');
    } finally {
      // Not when a key since has let them go.
      if (identical(_waiting, held)) {
        _waiting = null;
        if (lasts()) _release(held.keys);
      }
    }
  }

  // One of [waiting] may wait for the clipboard again; the rest then follow it.
  void _release(List<(KeyEvent, _HeldKeys)> waiting) {
    while (waiting.isNotEmpty && _waiting == null) {
      final (event, keys) = waiting.removeAt(0);
      _replay(event, keys);
    }
    _waiting?.keys.addAll(waiting);
  }

  // A held key, for what is open now: Enter may have ended the draft.
  void _replay(KeyEvent event, HardwareKeyboard keys) {
    if (_name.sheet != null) {
      _name.key(event, keys);
    } else if (_draft != null) {
      _earlyKey(event, keys);
    } else {
      final command = SheetBoxViewState._mac ? keys.isMetaPressed : keys.isControlPressed;
      if (_gridKey(event.logicalKey, keys.isShiftPressed, command)) return;
      final typed = SheetBoxViewState._characterOf(event, keys);
      if (typed != null && _canEdit) _beginDraft(text: typed);
    }
  }
}
