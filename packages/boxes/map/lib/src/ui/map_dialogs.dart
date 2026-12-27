// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// What a map asks.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../map_model.dart';
import 'imagery_text.dart';
import 'import/map_crs_question.dart';
import 'import/map_import_flow.dart';

/// Whether the user turns imagery on, or with [isOn] shows the imagery a map
/// already has on: what it sends, and where.
Future<bool> askImagery(BuildContext context, {bool isOn = false}) async {
  final size = NotedMetrics.of(context).controlSize;
  final style = ButtonStyle(minimumSize: WidgetStatePropertyAll(Size(size, size)));
  final answer = await showDialog<bool>(
    context: context,
    useRootNavigator: true,
    builder: (context) => AlertDialog(
      title: Text(isOn ? 'Show imagery?' : 'Turn on imagery?'),
      content: const SingleChildScrollView(child: Text(imageryConsentText)),
      actions: [
        TextButton(style: style, onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(
          style: style,
          onPressed: () => Navigator.pop(context, true),
          child: Text(isOn ? 'Show' : 'Turn on'),
        ),
      ],
    ),
  );
  return answer ?? false;
}

/// Asks for a coordinate system of the list, as an import does: [preview] says
/// where each would put the layer before it is taken. Null when canceled, or
/// when [gone] says the map can't take an answer any more.
Future<MapCrsEntry?> askMapSystem(
  BuildContext context, {
  required String layer,
  required String current,
  required Future<MapPlacement> Function(MapCrsEntry entry) preview,
  required ValueListenable<bool> gone,
}) => showDialog<MapCrsEntry>(
  context: context,
  useRootNavigator: true,
  builder: (context) => _SystemDialog(layer: layer, current: current, preview: preview, gone: gone),
);

class _SystemDialog extends StatefulWidget {
  const _SystemDialog({required this.layer, required this.current, required this.preview, required this.gone});

  final String layer;
  final String current;
  final Future<MapPlacement> Function(MapCrsEntry entry) preview;
  final ValueListenable<bool> gone;

  @override
  State<_SystemDialog> createState() => _SystemDialogState();
}

class _SystemDialogState extends State<_SystemDialog> {
  final _search = FocusNode();

  @override
  void initState() {
    super.initState();
    widget.gone.addListener(_leave);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _search.requestFocus();
    });
  }

  @override
  void dispose() {
    widget.gone.removeListener(_leave);
    _search.dispose();
    super.dispose();
  }

  // Said while the tree is built or torn down, when nothing can be popped.
  void _leave() => scheduleMicrotask(() {
    if (!mounted) return;
    final route = ModalRoute.of(context)!, navigator = Navigator.of(context);
    route.isCurrent ? navigator.pop() : navigator.removeRoute(route);
  });

  @override
  Widget build(BuildContext context) => MapCrsQuestion(
    title: 'Coordinate system',
    intro:
        '${widget.layer} is read as ${widget.current} now. Pick the system its coordinates are in.',
    confirm: 'Change',
    question: MapImportAsking(file: widget.layer, waiting: 1, takesPrj: false),
    preview: (entry, {required forAll}) => widget.preview(entry),
    searchFocus: _search,
    onChoose: (entry, _) => Navigator.pop(context, entry),
    onPrj: (_, _) {},
    onCancel: () => Navigator.pop(context),
  );
}
