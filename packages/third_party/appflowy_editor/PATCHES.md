# Patches to appflowy_editor

Vendored from https://github.com/AppFlowy-IO/appflowy-editor at commit
`01eccc6ee36bd07698bd80915289fe7070478cd2` (version 6.1.0), the commit Noted
pinned before. Licence: `LICENSE` (dual AGPL-3.0 / MPL-2.0; Noted uses it under
MPL-2.0). Only `lib`, `assets`, `LICENSE`, `pubspec.yaml`, `README.md` and
`CHANGELOG.md` are kept; upstream's example, test and documentation folders are
left out. Files are as upstream, including the absence of per-file headers.

Upstream main (checked 2026-12-08, `cabdd281`) still builds its own
`TextInputConfiguration` in the keyboard service, so there is nothing to move to.

## 1. Caller-set text input configuration

- Files: `lib/src/editor/editor_component/service/editor.dart`,
  `lib/src/editor/editor_component/service/keyboard_service_widget.dart`.
- What: new optional `textInputConfigurationBuilder`
  (`TextInputConfiguration Function(TextInputConfiguration base)?`) on
  `AppFlowyEditor`, passed to `KeyboardServiceWidget`, which applies it to the
  configuration it attaches the text input with. Null keeps the default.
- Why: the encrypted box must open its input with
  `enableIMEPersonalizedLearning`, `enableSuggestions` and `autocorrect` off
  (invariant 3, decisions 0247 and 0250); upstream gives no way to set them.
