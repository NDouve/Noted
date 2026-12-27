// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../../map_model.dart';
import 'map_crs_question.dart';
import 'map_import_flow.dart';
import 'map_import_frame.dart';
import 'map_importer.dart' show PickMapFiles;

/// The one dialog of an import, from reading to adding. Escape cancels, and
/// closing it any way cancels what isn't committed yet.
class MapImportDialog extends StatefulWidget {
  const MapImportDialog({super.key, required this.flow, required this.files, required this.left, this.pickFiles});

  final MapImportFlow flow;
  final List<OfferedFile> files;

  /// Turns true when the map's view is gone, which closes the dialog.
  final ValueListenable<bool> left;
  final PickMapFiles? pickFiles;

  @override
  State<MapImportDialog> createState() => _MapImportDialogState();
}

class _MapImportDialogState extends State<MapImportDialog> {
  /// Null while files are read or stored.
  MapImportStep? _step;
  bool _isAdding = false;
  String _status = MapImportText.progress;
  bool _isClosed = false;

  // Where the focus starts in each step.
  final _cancelFocus = FocusNode();
  final _searchFocus = FocusNode();
  final _addFocus = FocusNode();
  final _closeFocus = FocusNode();

  MapImportFlow get _flow => widget.flow;

  @override
  void initState() {
    super.initState();
    _flow
      ..onReading = ((file) => _say(MapImportText.reading(file)))
      ..onStoring = (file) => _say(MapImportText.storing(file));
    _flow.target.changes.addListener(_targetChanged);
    widget.left.addListener(_leave);
    // It can be told before it is built.
    if (widget.left.value) _leave();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _do(() => _flow.read(widget.files));
    });
    _focusOn(_cancelFocus);
  }

  @override
  void dispose() {
    _flow.target.changes.removeListener(_targetChanged);
    widget.left.removeListener(_leave);
    _flow
      ..onReading = null
      ..onStoring = null
      ..cancel();
    for (final node in [_cancelFocus, _searchFocus, _addFocus, _closeFocus]) {
      node.dispose();
    }
    super.dispose();
  }

  void _say(String status) {
    if (mounted) setState(() => _status = status);
  }

  // The page can say so while it builds.
  void _targetChanged() => scheduleMicrotask(() {
    if (!mounted || _isClosed) return;
    if (_flow.checkTarget() case final MapImportRefused end) _show(end);
  });

  // Said while the view is disposed, when nothing can be popped yet.
  void _leave() => scheduleMicrotask(_close);

  Future<void> _do(Future<MapImportStep> Function() work, {bool isAdding = false}) async {
    setState(() {
      _step = null;
      _isAdding = isAdding;
      _status = MapImportText.progress;
    });
    _focusOn(_cancelFocus);
    final step = await work();
    if (mounted && !_isClosed) _show(step);
  }

  void _show(MapImportStep step) {
    if (step is MapImportAdded || step is MapImportCanceled) return _close();
    setState(() => _step = step);
    _focusOn(switch (step) {
      MapImportAsking() => _searchFocus,
      MapImportReport() => _addFocus,
      _ => _closeFocus,
    });
  }

  /// Once [node]'s widget is built.
  void _focusOn(FocusNode node) => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted && node.context != null) node.requestFocus();
  });

  void _cancel() {
    _flow.cancel();
    _close();
  }

  void _close() {
    if (_isClosed || !mounted) return;
    _isClosed = true;
    final route = ModalRoute.of(context)!, navigator = Navigator.of(context);
    route.isCurrent ? navigator.pop() : navigator.removeRoute(route);
  }

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {const SingleActivator(LogicalKeyboardKey.escape): _cancel},
    // Focus that is dropped stays in the dialog, where Escape still hears it.
    child: FocusScope(
      // Each step is built anew: a button must not keep the focus ring of the
      // one that was in its place.
      child: KeyedSubtree(
        key: ValueKey(_step),
        child: switch (_step) {
          null => _working(context),
          final MapImportAsking question => MapCrsQuestion(
            preview: (entry, {required forAll}) => _flow.preview(entry.crs, forAll: forAll),
            question: question,
            searchFocus: _searchFocus,
            pickFiles: widget.pickFiles,
            onChoose: (entry, forAll) => _do(() => _flow.choose(entry, forAll: forAll)),
            onPrj: (prj, forAll) => _do(() => _flow.usePrj(prj, forAll: forAll)),
            onCancel: _cancel,
          ),
          final MapImportReport report => _report(context, report),
          MapImportRefused(:final reason) => _refused(context, reason),
          // These close the dialog.
          MapImportAdded() || MapImportCanceled() => const SizedBox.shrink(),
        },
      ),
    ),
  );

  Widget _working(BuildContext context) => MapImportFrame(
    title: _isAdding ? MapImportText.addingTitle : MapImportText.readingTitle,
    body: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const LinearProgressIndicator(semanticsLabel: MapImportText.progress),
        SizedBox(height: NotedMetrics.of(context).space3),
        Semantics(liveRegion: true, child: Text(_status, maxLines: 3, overflow: TextOverflow.ellipsis)),
      ],
    ),
    actions: [TextButton(focusNode: _cancelFocus, onPressed: _cancel, child: const Text(MapImportText.cancel))],
  );

  Widget _report(BuildContext context, MapImportReport report) {
    final m = NotedMetrics.of(context);
    return MapImportFrame(
      title: MapImportText.reportTitle,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final layer in report.layers)
            Padding(
              padding: EdgeInsets.only(bottom: m.space4),
              child: Semantics(
                container: true,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      layer.name,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    for (final line in layer.lines) Text(line),
                  ],
                ),
              ),
            ),
          if (report.leftOut case final leftOut?) Text(leftOut),
        ],
      ),
      actions: [
        TextButton(onPressed: _cancel, child: const Text(MapImportText.cancel)),
        FilledButton(
          focusNode: _addFocus,
          onPressed: () => _do(_flow.add, isAdding: true),
          child: const Text(MapImportText.add),
        ),
      ],
    );
  }

  Widget _refused(BuildContext context, String reason) => MapImportFrame(
    title: MapImportText.refusedTitle,
    body: Semantics(liveRegion: true, child: Text(reason)),
    actions: [FilledButton(focusNode: _closeFocus, onPressed: _close, child: const Text(MapImportText.close))],
  );
}
