// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';
import 'package:re_editor/re_editor.dart' show CodeLineEditingController;

import 'code_codec.dart';
import 'code_editor_box.dart';
import 'code_highlighting.dart';

/// Shown when an edit or paste would take a code block over its cap.
const String codeBlockCapNotice = 'A code block holds up to 256 KB. Use a text file for more.';

/// The code block module's command ids.
abstract final class CodeCommands {
  /// Adds a code block.
  static const String insert = 'noted.code.insert';
}

/// The size of a new code block.
const Size newCodeBoxSize = Size(480, 240);

/// The code block module (`noted.code`): source code in a monospace editor
/// with line numbers, a language and a Copy button.
final class CodeModule extends BoxModule<CodeData> {
  const CodeModule();

  // Highlighting is parked: no language has a theme (see CodeHighlighting).
  static const CodeHighlighting _highlighting = NoCodeHighlighting();

  @override
  BoxCodec<CodeData> get codec => const CodeCodec();

  @override
  List<Command> commands(CommandHost host) => [
    Command(
      id: CodeCommands.insert,
      label: 'Insert code block',
      icon: Icons.code_rounded,
      text: () => 'Code block',
      enabled: () => !host.controller.readOnly,
      listenable: host.controller,
      invoke: () => insertCodeBlock(host.controller, host.viewCentre),
    ),
  ];

  @override
  Widget buildEditor(BuildContext context, BoxContext<CodeData> box) => CodeEditorBox<CodeData>(
    box: box,
    codec: codec,
    textOf: (d) => d.text,
    withText: (d, text) => d.copyWith(text: text),
    undoFor: CodeEdit.new,
    maxBytes: codeBlockMaxBytes,
    capNotice: codeBlockCapNotice,
    language: box.data.language,
    highlighting: _highlighting,
    headerBuilder: (context, editor) => _CodeHeader(
      language: editor.data.language,
      onLanguage: (id) => editor.editData(editor.data.copyWith(language: id)),
      onCopy: editor.copyText,
    ),
  );

  @override
  Widget buildView(BuildContext context, BoxContext<CodeData> box) => _CodeView(data: box.data);

  @override
  List<ExportFormat> exportFormats(CodeData data) => [
    ExportFormat('text', 'Text (.${codeLanguageFor(data.language).extension})', codeLanguageFor(data.language).extension),
  ];

  /// The text, exactly, as a file with the language's extension.
  @override
  Future<ExportedFile?> export(CodeData data, ExportFormat format, ExportContext context) async =>
      ExportedFile('', Uint8List.fromList(utf8.encode(data.text)));
}

/// Adds an empty code block in the middle of the view, or else below the
/// selected box or the page's content, and selects it.
void insertCodeBlock(CanvasController c, Offset? centre) {
  if (c.readOnly) return;
  const size = newCodeBoxSize;
  Bounds at;
  if (centre != null) {
    at = Bounds(centre.dx - size.width / 2, centre.dy - size.height / 2, size.width, size.height);
  } else {
    const gap = 16.0;
    const margin = 40.0;
    Bounds? sel;
    for (final n in c.page.nodes) {
      if (n.id == c.selectedId) sel = n.bounds;
    }
    var x = margin, y = margin;
    if (sel != null) {
      x = sel.x;
      y = sel.bottom + gap;
    } else {
      final all = c.page.nodes.map((n) => n.bounds).nonNulls.toList();
      if (all.isNotEmpty) {
        final u = all.reduce((a, b) => a.union(b));
        x = u.x;
        y = u.bottom + gap;
      }
    }
    at = Bounds(x, y, size.width, size.height);
  }
  c.insertBox(createBox(const CodeCodec(), at, device: c.deviceName), autofocus: true);
}

class _CodeHeader extends StatelessWidget {
  const _CodeHeader({required this.language, required this.onCopy, this.onLanguage});

  final String language;
  final VoidCallback onCopy;

  /// Null in the read-only view: the language is only named.
  final ValueChanged<String>? onLanguage;

  @override
  Widget build(BuildContext context) {
    final m = NotedMetrics.of(context);
    final scheme = Theme.of(context).colorScheme;
    final small = NotedTypography.of(context).small;
    final name = codeLanguageFor(language).name;
    final muted = small.copyWith(color: scheme.onSurfaceVariant);
    // Both controls are one control high; the language label starts where
    // the code's gutter does (the surface's left margin, space2).
    final label = Padding(
      padding: EdgeInsets.symmetric(horizontal: m.space2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(name, style: muted),
          if (onLanguage != null) Icon(Icons.arrow_drop_down, size: m.icon, color: scheme.onSurfaceVariant),
        ],
      ),
    );
    return SizedBox(
      height: m.control,
      child: Row(
        children: [
          if (onLanguage == null)
            label
          else
            PopupMenuButton<String>(
              tooltip: 'Language',
              padding: EdgeInsets.zero,
              initialValue: codeLanguageFor(language).id,
              onSelected: onLanguage,
              itemBuilder: (_) => [
                for (final l in codeLanguages) PopupMenuItem<String>(value: l.id, child: Text(l.name)),
              ],
              child: SizedBox(height: m.control, child: Center(child: label)),
            ),
          const Spacer(),
          TextButton.icon(
            onPressed: onCopy,
            icon: Icon(Icons.copy_rounded, size: m.icon),
            label: const Text('Copy'),
            style: TextButton.styleFrom(
              textStyle: small,
              minimumSize: Size(0, m.control),
              visualDensity: VisualDensity.standard,
              padding: EdgeInsets.symmetric(horizontal: m.space2),
            ),
          ),
        ],
      ),
    );
  }
}

// The read-only code block: the same surface as the editor, read-only.
class _CodeView extends StatefulWidget {
  const _CodeView({required this.data});

  final CodeData data;

  @override
  State<_CodeView> createState() => _CodeViewState();
}

class _CodeViewState extends State<_CodeView> {
  late final CodeLineEditingController _ctl = CodeLineEditingController.fromText(widget.data.text);

  @override
  void didUpdateWidget(_CodeView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.data.text != _ctl.text) {
      _ctl.text = widget.data.text;
      _ctl.clearHistory();
    }
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _CodeHeader(
          language: widget.data.language,
          onCopy: () => Clipboard.setData(ClipboardData(text: widget.data.text)),
        ),
        Expanded(child: buildCodeSurface(context, controller: _ctl, readOnly: true)),
      ],
    );
  }
}
