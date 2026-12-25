// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../../map_model.dart';
import 'map_import_flow.dart';
import 'map_import_frame.dart';
import 'map_importer.dart' show PickMapFiles;

/// The question for a system: one from the list, with nothing preselected, and
/// where it puts the file before it is taken; or a `.prj` file. An import asks
/// it for a shapefile without one, and a layer whose system the user chose can
/// be asked again.
class MapCrsQuestion extends StatefulWidget {
  const MapCrsQuestion({
    super.key,
    required this.preview,
    required this.question,
    required this.searchFocus,
    required this.onChoose,
    required this.onPrj,
    required this.onCancel,
    this.pickFiles,
    this.title = MapImportText.questionTitle,
    this.intro,
    this.confirm = MapImportText.next,
  });

  /// Where an entry puts the coordinates.
  final Future<MapPlacement> Function(MapCrsEntry entry, {required bool forAll}) preview;
  final MapImportAsking question;
  final String title;

  /// Over the search field; the import's question about [question]'s file when
  /// null.
  final String? intro;

  /// What the button that takes the entry is called.
  final String confirm;
  final FocusNode searchFocus;
  final void Function(MapCrsEntry entry, bool forAll) onChoose;
  final void Function(OfferedFile prj, bool forAll) onPrj;
  final VoidCallback onCancel;

  /// Null for no `.prj` button.
  final PickMapFiles? pickFiles;

  @override
  State<MapCrsQuestion> createState() => _MapCrsQuestionState();
}

class _MapCrsQuestionState extends State<MapCrsQuestion> {
  final _scroll = ScrollController();
  final _placementKey = GlobalKey();
  List<MapCrsEntry> _found = mapCrsList;
  MapCrsEntry? _selected;
  bool _forAll = true;

  /// Where [_selected] puts the coordinates; null until that is known.
  MapPlacement? _placement;
  bool _isPlacing = false;
  bool _isPicking = false;
  String? _pickProblem;

  // Of the list, as it was built last.
  double _rowHeight = 0, _listHeight = 0;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  bool get _canContinue => _placement != null && _placement!.problem == null && !_isPicking;

  void _select(MapCrsEntry entry) {
    if (entry == _selected) return;
    setState(() {
      _selected = entry;
      _placement = null;
    });
    _place();
  }

  /// One at a time: a key held down doesn't convert the file for every row it
  /// passes.
  Future<void> _place() async {
    if (_isPlacing) return;
    _isPlacing = true;
    while (_selected != null) {
      final entry = _selected!, forAll = _forAll;
      final placement = await widget.preview(entry, forAll: forAll);
      if (!mounted) return;
      if (entry != _selected || forAll != _forAll) continue;
      setState(() => _placement = placement);
      break;
    }
    _isPlacing = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final shown = _placementKey.currentContext;
      if (shown == null) return;
      Scrollable.ensureVisible(shown, alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
    });
  }

  void _search(String text) {
    setState(() {
      _found = searchMapCrs(text);
      // Only what is in the list can be continued with.
      if (_selected != null && !_found.contains(_selected)) {
        _selected = null;
        _placement = null;
      }
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _move(int by) {
    if (_found.isEmpty) return;
    final at = _selected == null ? -1 : _found.indexOf(_selected!);
    final to = at < 0 ? 0 : (at + by).clamp(0, _found.length - 1);
    _select(_found[to]);
    if (!_scroll.hasClients) return;
    final top = to * _rowHeight, bottom = top + _rowHeight;
    if (top < _scroll.offset) {
      _scroll.jumpTo(top);
    } else if (bottom > _scroll.offset + _listHeight) {
      _scroll.jumpTo(bottom - _listHeight);
    }
  }

  void _continue() {
    if (_canContinue) widget.onChoose(_selected!, _forAll);
  }

  Future<void> _pickPrj() async {
    setState(() {
      _isPicking = true;
      _pickProblem = null;
    });
    var files = const <OfferedFile>[];
    String? problem;
    try {
      files = await widget.pickFiles!();
    } on Object catch (e) {
      debugPrint('Noted: picking a .prj failed: ${e.runtimeType}');
      problem = MapImportText.unpicked;
    }
    if (!mounted) return;
    setState(() {
      _isPicking = false;
      _pickProblem = problem;
    });
    if (files.isEmpty) return;
    // Picked with the rest of a shapefile, the .prj is the one meant.
    final prj = files.where((file) => file.name.toLowerCase().endsWith('.prj')).firstOrNull ?? files.first;
    widget.onPrj(prj, _forAll);
  }

  @override
  Widget build(BuildContext context) {
    final m = NotedMetrics.of(context);
    final theme = Theme.of(context);
    final question = widget.question;
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    _rowHeight = m.space4 + 62 * scale;
    _listHeight = math.max(_rowHeight, math.min(4 * _rowHeight, MediaQuery.sizeOf(context).height * 0.35));
    final problem = _pickProblem ?? question.problem;

    return MapImportFrame(
      title: widget.title,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.intro ?? MapImportText.question(question.file)),
          if (problem != null) ...[
            SizedBox(height: m.space2),
            Semantics(
              liveRegion: true,
              child: Text(problem, style: TextStyle(color: theme.colorScheme.error)),
            ),
          ],
          SizedBox(height: m.space3),
          CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.arrowDown): () => _move(1),
              const SingleActivator(LogicalKeyboardKey.arrowUp): () => _move(-1),
            },
            child: TextField(
              key: const ValueKey('map-import-search'),
              focusNode: widget.searchFocus,
              decoration: const InputDecoration(
                labelText: MapImportText.search,
                prefixIcon: Icon(Icons.search_rounded),
              ),
              onChanged: _search,
              // A click elsewhere in the dialog keeps the keyboard here.
              onTapOutside: (_) {},
              // Keeps the focus: Enter before the check is done does nothing.
              onEditingComplete: _continue,
            ),
          ),
          SizedBox(height: m.space2),
          SizedBox(
            height: _listHeight,
            child: DecoratedBox(
              decoration: BoxDecoration(border: Border.all(color: theme.colorScheme.outline)),
              // The search field keeps the focus, and its arrows move here.
              child: ExcludeFocus(
                child: _found.isEmpty
                    ? const Center(child: Text(MapImportText.noMatch))
                    : ListView.builder(
                        key: const ValueKey('map-import-systems'),
                        controller: _scroll,
                        itemExtent: _rowHeight,
                        itemCount: _found.length,
                        itemBuilder: (context, i) => _row(context, _found[i]),
                      ),
              ),
            ),
          ),
          if (_selected != null) ...[SizedBox(height: m.space2), _chosen(context)],
          if (question.waiting > 1)
            CheckboxListTile(
              key: const ValueKey('map-import-for-all'),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(MapImportText.forAll(question.waiting)),
              value: _forAll,
              onChanged: (value) {
                setState(() {
                  _forAll = value!;
                  _placement = null;
                });
                if (_selected != null) _place();
              },
            ),
        ],
      ),
      actions: [
        if (question.takesPrj && widget.pickFiles != null)
          TextButton(onPressed: _isPicking ? null : _pickPrj, child: const Text(MapImportText.usePrj)),
        TextButton(onPressed: widget.onCancel, child: const Text(MapImportText.cancel)),
        FilledButton(onPressed: _canContinue ? _continue : null, child: Text(widget.confirm)),
      ],
    );
  }

  Widget _row(BuildContext context, MapCrsEntry entry) {
    final m = NotedMetrics.of(context);
    final theme = Theme.of(context);
    final isSelected = entry == _selected;
    return Semantics(
      container: true,
      button: true,
      selected: isSelected,
      child: Material(
        color: isSelected ? theme.colorScheme.primaryContainer : Colors.transparent,
        child: InkWell(
          key: ValueKey(entry.id),
          onTap: () => _select(entry),
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: m.space3),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(entry.name, maxLines: 2, overflow: TextOverflow.ellipsis),
                      Text(entry.id, maxLines: 1, style: theme.textTheme.bodySmall),
                    ],
                  ),
                ),
                if (isSelected) const Icon(Icons.check_rounded),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// The selected system, and where it puts the file.
  Widget _chosen(BuildContext context) {
    final theme = Theme.of(context);
    final placement = _placement, entry = _selected!;
    return Semantics(
      key: _placementKey,
      container: true,
      liveRegion: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('${entry.name}, ${entry.id}', style: const TextStyle(fontWeight: FontWeight.w600)),
          switch (placement) {
            null => const Text(MapImportText.checking),
            (bounds: _, :final problem?) => Text(problem, style: TextStyle(color: theme.colorScheme.error)),
            (:final bounds, problem: _) => Text(MapImportText.bounds(bounds)),
          },
        ],
      ),
    );
  }
}
