// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../data/data_field.dart';
import '../data/data_value.dart';
import '../data/query.dart';
import '../model/report_box.dart';
import '../model/report_source.dart';
import '../model/shown_value.dart';
import '../model/slicer_commands.dart';
import '../model/slicer_data.dart';
import '../source/page_report.dart';
import '../source/slicer_reader.dart';
import '../source/snapshot_keeper.dart';
import '../source/source_reader.dart';
import '../source/visual_state.dart';
import 'slicer_list.dart';
import 'slicer_module.dart';
import 'slicer_offers.dart';
import 'slicer_range.dart';
import 'slicer_tools.dart';

/// A Slicer box on the page.
///
/// Without a source or a field it offers what the Visuals of the page read, then
/// the fields of that source; with both, the values to pick or the two bounds of
/// a range. Nothing of a source that can't be read is on the screen.
class SlicerBoxView extends StatefulWidget {
  const SlicerBoxView({super.key, required this.module, required this.box, required this.editable});

  final SlicerModule module;
  final BoxContext<SlicerData> box;

  /// False on a read-only page and for a sealed box: shown, not changeable.
  final bool editable;

  @override
  State<SlicerBoxView> createState() => _SlicerBoxViewState();
}

/// What the user is choosing in place of the values.
enum _Step { source, field }

enum _MenuAction { rename, field, source }

class _SlicerBoxViewState extends State<SlicerBoxView> implements SlicerTarget {
  CanvasController? _canvas;
  SlicerReader? _reader;
  Listenable? _files;

  final FocusNode _root = FocusNode(debugLabel: 'Slicer', skipTraversal: true);
  final FocusNode _list = FocusNode(debugLabel: 'Slicer values');
  final FocusNode _first = FocusNode(debugLabel: 'Slicer first choice');
  final FocusNode _titleFocus = FocusNode(debugLabel: 'Slicer title');
  final TextEditingController _search = TextEditingController(), _title = TextEditingController();
  final ScrollController _scroll = ScrollController();
  final GlobalKey _view = GlobalKey();
  final RangeDraft _range = RangeDraft();

  /// The step asked for in the menu; null is what the data calls for.
  _Step? _step;

  /// The source picked here, whose field isn't yet.
  ReportSource? _chosen;

  /// Whether [_chosen] becomes the source once it is read, if it has the field.
  /// What it gets later moves nothing.
  bool _isMoving = false;

  SourceFields? _fields;

  /// What [_fields] was read from.
  Object? _fieldsKey;

  bool _isRenaming = false;
  bool _wantsFirst = false;
  bool _isScheduled = false;
  String? _notice;

  String get _id => widget.box.boxId;

  // The page's, which is newer than the widget's after a snapshot commit.
  SlicerData get _data => switch (_canvas?.boxes[_id]?.data) {
    final SlicerData data => data,
    _ => widget.box.data,
  };

  bool get _canEdit => widget.editable && _canvas != null && !_canvas!.readOnly && !_data.isNewer;

  @override
  CanvasController? get canvas => _canvas;

  @override
  bool get canClear => _canEdit && _data.isFiltering;

  @override
  void clear() {
    _range.drop?.call();
    _commitDrafts();
    _change(SlicerCommands.pickAll);
  }

  // What was typed before an edit here is written before it, so that undo
  // takes the steps back in the order the user made them.
  void _commitDrafts() => _canvas?.commitOpenEditors();

  // Life -------------------------------------------------------------------

  @override
  void initState() {
    super.initState();
    _titleFocus.addListener(() {
      if (!_titleFocus.hasFocus && mounted) _renamed();
    });
    if (widget.editable && widget.box.autofocus) _afterFrame(_root.requestFocus);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // A view drawn for a picture reads no source.
    final canvas = widget.box.offscreen ? null : context.findAncestorStateOfType<PageCanvasState>()?.controller;
    if (identical(canvas, _canvas)) return;
    _leave();
    _canvas = canvas;
    if (canvas == null) return;
    canvas.boxes.changes.addListener(_changed);
    canvas.editorFocusHeld.addListener(_focusHeld);
    _reader = SlicerReader(
      PageReport.of(canvas.boxes),
      isConflicted: (id) => canvas.conflictedBoxes.any((box) => box.id == id),
    )..addListener(_changed);
    _show();
    _schedule();
  }

  @override
  void didUpdateWidget(SlicerBoxView oldWidget) {
    super.didUpdateWidget(oldWidget);
    _show();
    _schedule();
  }

  void _leave() {
    _canvas?.boxes.changes.removeListener(_changed);
    _canvas?.editorFocusHeld.removeListener(_focusHeld);
    _canvas?.removeEditorCommit(_renamed);
    _files?.removeListener(_filesChanged);
    _files = null;
    _reader?.dispose();
    _reader = null;
  }

  @override
  void dispose() {
    _leave();
    final active = widget.module.active;
    SchedulerBinding.instance.addPostFrameCallback((_) => active.leave(this));
    for (final node in [_root, _list, _first, _titleFocus]) {
      node.dispose();
    }
    _search.dispose();
    _title.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _afterFrame(VoidCallback run) {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (mounted) run();
    });
    SchedulerBinding.instance.scheduleFrame();
  }

  // setState, or after the frame while one is being built.
  void _update([VoidCallback? change]) {
    change?.call();
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      _afterFrame(() => setState(() {}));
    } else {
      setState(() {});
    }
  }

  // Reading ----------------------------------------------------------------

  void _show() {
    final files = widget.box.attachments?.changes;
    if (files != _files) {
      _files?.removeListener(_filesChanged);
      _files = files?..addListener(_filesChanged);
    }
    _reader?.show(_data, attachments: widget.box.attachments);
  }

  void _changed() {
    _update();
    _schedule();
  }

  // A file that wasn't there may have come.
  void _filesChanged() {
    if (_fields?.problem != null) _fieldsKey = null;
    _changed();
  }

  void _schedule() {
    if (_isScheduled) return;
    _isScheduled = true;
    _afterFrame(_refresh);
  }

  /// Everything that mustn't happen while a widget is built.
  void _refresh() {
    _isScheduled = false;
    final canvas = _canvas, reader = _reader;
    if (canvas == null || reader == null) return;
    _show();
    final node = canvas.page.node(_id);
    SnapshotKeeper(reader.report, _id).settleSlicer(
      _data,
      reader.settled,
      isReadOnly: canvas.readOnly || !widget.editable,
      isSealed: node is BoxRecord && node.isSealed,
      commit: (data) {
        widget.box.commit(data);
        _schedule();
      },
    );
    _readFields();
    widget.module.active.changed(this);
    _update();
  }

  /// What the user is choosing: a source among [offers], or a field of one.
  ({_Step? step, ReportSource? source}) _choosing(SlicerData data, List<SlicerOffer> offers) {
    if (!_canEdit) return (step: null, source: null);
    final step = _step ?? (data.source == null ? _Step.source : (data.field == null ? _Step.field : null));
    ReportSource? offered(ReportSource? wanted) =>
        offers.where((offer) => sameSource(offer.source, wanted)).firstOrNull?.source;
    switch (step) {
      case _Step.source:
        // In place of a source that there is, only one the user chose.
        final source = offered(_chosen) ?? (_step == null && offers.length == 1 ? offers.single.source : null);
        return (step: source == null ? _Step.source : _Step.field, source: source);
      case _Step.field:
        // A file is read through a Visual; without one the reader says so.
        final source = switch (data.source) {
          final FileHashRef ref => offered(ref),
          final ref => ref,
        };
        return (step: source == null ? null : _Step.field, source: source);
      case null:
        return (step: null, source: null);
    }
  }

  Object _keyOf(ReportSource source) {
    if (source is! SheetRef) {
      return source is FileRef ? (source.hash, source.isCsv, source.delimiter, source.header) : source;
    }
    final box = _canvas!.boxes[source.box];
    final SheetArea? range = source.range;
    return (source.box, source.sheet, range, source.header, box?.state, identityHashCode(box?.data));
  }

  void _readFields() {
    final canvas = _canvas!, reader = _reader!;
    final source = _choosing(_data, slicerOffers(canvas.boxes)).source;
    if (source == null) {
      _fields = null;
      _fieldsKey = null;
      return;
    }
    final key = _keyOf(source);
    if (key == _fieldsKey) return;
    _fields = null;
    _fieldsKey = key;
    reader.readFields(source, attachments: widget.box.attachments).then((fields) {
      if (!mounted || key != _fieldsKey) return;
      _update(() => _fields = fields);
      if (fields != null) _keepField(fields);
    });
  }

  // Another source that has the field too needs no choice of one: the field and
  // its pick stay.
  void _keepField(SourceFields fields) {
    if (!_isMoving || fields.problem != null) return;
    _isMoving = false;
    if (sameSource(_data.source, fields.source)) return;
    SlicerData moved(SlicerData data) => SlicerCommands.pickSource(data, fields.source, fields.columns, fields.types);
    if (moved(_data).field != null && _change(moved)) _go(null);
  }

  // Edits ------------------------------------------------------------------

  /// Makes [change] one commit and one undo step. False when it is refused.
  bool _change(SlicerData Function(SlicerData data) change) {
    final canvas = _canvas, data = canvas?.boxes[_id]?.data;
    if (!_canEdit || data is! SlicerData) return false;
    final step = ReportChange.of(data, change(data));
    if (step == null) return true;
    if (step.refusal case final refusal?) {
      _update(() => _notice = refusal);
      return false;
    }
    canvas!.editBox(_id, step.data, undo: step.undo);
    _notice = null;
    _show();
    widget.module.active.changed(this);
    _changed();
    return true;
  }

  // A part that has the focus is about to go: the box keeps it, or the keys
  // would go to the canvas, where Delete takes the box.
  bool _holdFocus() {
    final had = _root.hasFocus;
    if (had) _root.requestFocus();
    return had;
  }

  void _go(_Step? step, [ReportSource? chosen]) {
    _wantsFirst = _holdFocus();
    if (step == _Step.source && chosen == null) {
      // The only one there is now needs no list.
      final offers = slicerOffers(_canvas!.boxes);
      if (offers.length == 1) chosen = offers.single.source;
    }
    _update(() {
      _step = step;
      _chosen = chosen;
      _isMoving = step == _Step.source && chosen != null;
      _notice = null;
    });
    _schedule();
  }

  void _pickField(SourceFields fields, int index) {
    final column = fields.columns[index], type = fields.types[index];
    _holdFocus();
    final picked = _change((data) {
      final isSameSource = sameSource(data.source, fields.source), field = data.field;
      final isSameColumn = field?.name == column.name && field?.nth == column.nth && field?.of == column.of;
      if (isSameSource && isSameColumn && field?.type == type) return data;
      final next = isSameSource ? data : SlicerCommands.pickSource(data, fields.source);
      return SlicerCommands.pickField(next, column, type);
    });
    if (!picked) return;
    _search.clear();
    _go(null);
  }

  void _toggle(Object? value) {
    _commitDrafts();
    _change((data) {
      final picked = _picked(data);
      if (!picked.remove(value)) picked.add(value);
      return SlicerCommands.pickValues(data, picked);
    });
  }

  void _chooseFromMenu(_MenuAction action) {
    _range.isHeld = false;
    switch (action) {
      case _MenuAction.rename:
        // The title takes the focus from the range, which writes its draft.
        _rename();
      case _MenuAction.field || _MenuAction.source:
        // What is typed was for the range that is being replaced.
        _range.drop?.call();
        _go(action == _MenuAction.field ? _Step.field : _Step.source);
    }
  }

  // The picked values as values of the field's type.
  static List<Object?> _picked(SlicerData data) {
    final field = data.field, pick = data.pick;
    if (field == null || pick is! PickValues) return [];
    return [
      for (final stored in pick.values)
        if (convertValue(field.type, stored) case final value when value is! DataFault) value,
    ];
  }

  void _rename() {
    if (!_canEdit) return;
    _title.text = _data.title;
    _title.selection = TextSelection(baseOffset: 0, extentOffset: _title.text.length);
    _canvas!.addEditorCommit(_renamed, boxId: _id);
    _update(() => _isRenaming = true);
    _afterFrame(_titleFocus.requestFocus);
  }

  // The typed title ends: it is written.
  void _renamed() {
    if (!_isRenaming) return;
    _endRename();
    final title = _title.text.trim();
    _change((data) => SlicerCommands.setTitle(data, title));
    _update();
  }

  void _endRename() {
    _isRenaming = false;
    _canvas?.removeEditorCommit(_renamed);
  }

  // Focus ------------------------------------------------------------------

  void _focusChanged(bool focused) {
    if (focused) {
      widget.module.active.enter(this);
    } else {
      _focusHeld();
    }
  }

  // A menu that holds the focus for a moment leaves the box active.
  void _focusHeld() {
    if (!mounted || _root.hasFocus || (_canvas?.editorFocusHeld.value ?? false)) return;
    widget.module.active.leave(this);
  }

  // Escape leaves a choice that can be left, then empties the search.
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent || event.logicalKey != LogicalKeyboardKey.escape) return KeyEventResult.ignored;
    if (_isRenaming) {
      _holdFocus();
      _update(_endRename);
    } else if (_step != null || _chosen != null) {
      _go(null);
    } else if (_search.text.isNotEmpty) {
      _update(_search.clear);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  // Build ------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final data = _data;
    if (_wantsFirst) {
      _afterFrame(() {
        if (!_wantsFirst || _first.context == null) return;
        _wantsFirst = false;
        _first.requestFocus();
      });
    }
    return Focus(
      focusNode: _root,
      onKeyEvent: _onKey,
      onFocusChange: _focusChanged,
      child: Material(
        type: MaterialType.transparency,
        child: BoxScrollScope(
          child: LayoutBuilder(builder: (context, constraints) => _box(context, data, constraints.maxHeight)),
        ),
      ),
    );
  }

  // The header and the search stay in place where there is room for them.
  Widget _box(BuildContext context, SlicerData data, double height) {
    final metrics = NotedMetrics.of(context);
    final fixed = <Widget>[_header(context, data)];
    final slivers = <Widget>[];
    if (_notice case final notice?) fixed.add(_sentence(context, notice, isError: true));
    _body(context, data, fixed, slivers);
    final side = EdgeInsets.symmetric(horizontal: metrics.space2);
    final isTall = height >= (fixed.length + 3) * slicerRowHeight(context);
    final view = CustomScrollView(
      key: _view,
      controller: _scroll,
      slivers: [
        for (final part in [if (!isTall) ...fixed])
          SliverPadding(
            padding: side,
            sliver: SliverToBoxAdapter(child: part),
          ),
        // The key keeps what is typed when a sentence comes before it.
        for (final sliver in slivers) SliverPadding(key: sliver.key, padding: side, sliver: sliver),
        SliverToBoxAdapter(child: SizedBox(height: metrics.space2)),
      ],
    );
    if (!isTall) return view;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final part in fixed) Padding(padding: side, child: part),
        Expanded(child: view),
      ],
    );
  }

  Widget _header(BuildContext context, SlicerData data) {
    final metrics = NotedMetrics.of(context);
    final type = NotedTypography.of(context);
    final name = data.field?.name ?? 'Chart filter';
    final canChange = _canEdit && data.source != null;
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: metrics.controlSize + metrics.space1),
      child: Row(
        children: [
          Expanded(
            child: _isRenaming
                ? TextField(
                    key: const ValueKey('slicer-title'),
                    controller: _title,
                    focusNode: _titleFocus,
                    style: type.boxTitle,
                    decoration: InputDecoration(isDense: true, hintText: name),
                    onEditingComplete: () {
                      _holdFocus();
                      _renamed();
                    },
                  )
                : Semantics(
                    header: true,
                    child: Text(
                      data.title.trim().isNotEmpty ? data.title : name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: type.boxTitle,
                    ),
                  ),
          ),
          if (_canEdit && data.isFiltering)
            IconButton(
              key: const ValueKey('slicer-clear'),
              iconSize: metrics.icon,
              tooltip: 'Clear',
              icon: const Icon(Icons.filter_alt_off_rounded),
              onPressed: () {
                _holdFocus();
                clear();
              },
            ),
          if (canChange)
            PopupMenuButton<_MenuAction>(
              key: const ValueKey('slicer-menu'),
              iconSize: metrics.icon,
              tooltip: 'Chart filter options',
              icon: const Icon(Icons.more_vert_rounded),
              onOpened: () => _range.isHeld = true,
              onCanceled: () => _range.isHeld = false,
              onSelected: _chooseFromMenu,
              itemBuilder: (context) => const [
                NotedMenuItem(value: _MenuAction.rename, label: 'Rename'),
                NotedMenuItem(value: _MenuAction.field, label: 'Change field'),
                NotedMenuItem(value: _MenuAction.source, label: 'Change source'),
              ],
            ),
        ],
      ),
    );
  }

  Widget _sentence(BuildContext context, String text, {bool isError = false}) {
    final metrics = NotedMetrics.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsets.symmetric(vertical: metrics.space1),
      child: Semantics(
        liveRegion: true,
        child: Text(
          text,
          style: NotedTypography.of(context).small.copyWith(color: isError ? scheme.error : scheme.onSurfaceVariant),
        ),
      ),
    );
  }

  Widget _choice(BuildContext context, String label, VoidCallback onPressed, {bool isFirst = false}) => TextButton(
    focusNode: isFirst ? _first : null,
    style: TextButton.styleFrom(
      minimumSize: Size.fromHeight(slicerRowHeight(context)),
      alignment: AlignmentDirectional.centerStart,
      padding: EdgeInsets.symmetric(horizontal: NotedMetrics.of(context).space2),
    ),
    onPressed: onPressed,
    // What tells two sources apart comes last.
    child: Text(label, maxLines: 2, overflow: TextOverflow.ellipsis),
  );

  // Adds what is under the header to [fixed], and what scrolls to [slivers].
  void _body(BuildContext context, SlicerData data, List<Widget> fixed, List<Widget> slivers) {
    void say(String text) => slivers.add(SliverToBoxAdapter(child: _sentence(context, text)));
    final canvas = _canvas;
    if (canvas == null) return say(_summary(data));
    final offers = slicerOffers(canvas.boxes);
    final choosing = _choosing(data, offers);
    // Also back from the fields of a picked source to the sources.
    final cancel = _step == null && _chosen == null
        ? null
        : SliverToBoxAdapter(child: _choice(context, 'Cancel', () => _go(null)));
    switch (choosing.step) {
      case _Step.source:
        if (offers.isEmpty) {
          say('This filters the charts on this page. Add a chart first.');
        } else {
          say('Filter the charts that read');
          slivers.add(
            SliverList.list(
              children: [
                for (final (i, offer) in offers.indexed)
                  _choice(context, offer.name, () => _go(_step, offer.source), isFirst: i == 0),
              ],
            ),
          );
        }
      case _Step.field:
        final fields = _fieldsKey == _keyOf(choosing.source!) ? _fields : null;
        if (fields == null) {
          say('Reading…');
        } else if (fields.problem case final problem?) {
          say(_why(problem));
        } else if (fields.columns.isEmpty) {
          say('The source has no columns.');
        } else {
          say('Filter by');
          slivers.add(
            SliverList.builder(
              itemCount: fields.columns.length,
              itemBuilder: (context, i) {
                final column = fields.columns[i];
                final name = column.nth > 0 ? '${column.name} (${column.nth + 1})' : column.name;
                return _choice(context, name, () => _pickField(fields, i), isFirst: i == 0);
              },
            ),
          );
        }
      case null:
        _values(context, data, offers, fixed, slivers, say);
    }
    if (cancel != null) slivers.add(cancel);
  }

  void _values(
    BuildContext context,
    SlicerData data,
    List<SlicerOffer> offers,
    List<Widget> fixed,
    List<Widget> slivers,
    void Function(String text) say,
  ) {
    final state = _reader?.state, source = data.source, field = data.field;
    if (source == null && !data.isNewer) return say('No field is picked.');
    final why = state is SlicerBlocked ? state.why : null, isCalculating = why is Calculating;
    final isUnused = source != null && !offers.any((offer) => sameSource(offer.source, source));
    final isNoFile = isUnused && why is SourceGone && why.isFile;
    if (why != null && !isCalculating && !isNoFile) {
      say(_why(why));
    } else if (isUnused) {
      say(_reader?.hasUnreadVisual ?? false ? unreadChartMayRead : noChartReads);
    }
    if (isUnused && _canEdit && offers.isNotEmpty) {
      slivers.add(
        SliverToBoxAdapter(
          child: _choice(context, 'Pick the source again', () {
            _range.drop?.call();
            _go(_Step.source);
          }),
        ),
      );
    }
    if (why != null && !isCalculating) return;
    final ready = state is SlicerReady && _isOf(state.data, data) ? state : null;
    if (field != null && (ready != null || isCalculating) && (field.type.isNumeric || field.type.isTemporal)) {
      final pick = data.pick, column = _columnOf(data);
      if (pick is PickNone) say('Nothing passes.');
      // Also while it calculates: someone may be typing.
      slivers.add(
        SliverToBoxAdapter(
          key: ValueKey(column),
          child: SlicerRange(
            type: field.type,
            min: pick is PickRange ? pick.min : null,
            max: pick is PickRange ? pick.max : null,
            lowest: ready?.min,
            highest: ready?.max,
            enabled: _canEdit,
            canvas: _canvas,
            boxId: _id,
            draft: _range,
            onPick: (min, max) =>
                _change((data) => _columnOf(data) == column ? SlicerCommands.pickRange(data, min, max) : data),
          ),
        ),
      );
    }
    if (isCalculating) return say(_why(why));
    if (ready == null || field == null || field.type.isNumeric || field.type.isTemporal) return;

    final choices = ready.choices;
    final picked = _picked(data).toSet();
    final present = {for (final choice in choices ?? const []) choice.value};
    final all = <SlicerRow>[
      // Without a list nobody knows whether a value is in the data.
      for (final value in picked)
        if (!present.contains(value))
          (value: value, label: groupText(value), isPicked: true, isMissing: choices != null),
      for (final (:value, rows: _) in choices ?? const <({Object? value, int rows})>[])
        (value: value, label: groupText(value), isPicked: picked.contains(value), isMissing: false),
    ];
    if (data.pick is PickNone) say('Nothing passes.');
    if (!data.isFiltering && all.isNotEmpty) say('Nothing picked: all rows are shown.');
    if (choices == null) {
      say('More than ${shownNumber(_reader!.report.limits.groups.toDouble())} different values, too many to list.');
    } else if (choices.length > 1000) {
      say('${shownNumber(choices.length.toDouble())} values');
    }
    var rows = all;
    if (all.length > 8 || _search.text.isNotEmpty) {
      fixed.add(_searchField(context));
      final query = _search.text.toLowerCase();
      if (query.isNotEmpty) {
        rows = [
          for (final row in all)
            if (row.label.toLowerCase().contains(query)) row,
        ];
      }
      if (rows.isEmpty) say('No value matches.');
    } else if (all.isEmpty && choices != null) {
      say('The source has no values.');
    }
    slivers.add(
      SlicerList(
        rows: rows,
        focusNode: _list,
        scroll: _scroll,
        enabled: _canEdit,
        onToggle: (row) => _toggle(row.value),
      ),
    );
  }

  Widget _searchField(BuildContext context) {
    final metrics = NotedMetrics.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: metrics.space1),
      child: Semantics(
        label: 'Search values',
        child: TextField(
          key: const ValueKey('slicer-search'),
          controller: _search,
          style: NotedTypography.of(context).body,
          decoration: const InputDecoration(isDense: true, hintText: 'Search'),
          onChanged: (_) => _update(() {
            if (_scroll.hasClients) _scroll.jumpTo(0);
          }),
        ),
      ),
    );
  }

  /// The column of the source that a range is for, and the draft of it.
  static Object _columnOf(SlicerData data) {
    final field = data.field;
    return (jsonEncode(data.json['source']), field?.name, field?.nth, field?.of, field?.type);
  }

  static bool _isOf(SlicerData answered, SlicerData data) {
    final a = answered.field, b = data.field;
    final isSameColumn = a?.name == b?.name && a?.nth == b?.nth && a?.of == b?.of;
    return isSameColumn && a?.type == b?.type && sameSource(answered.source, data.source);
  }

  static String _why(VisualState why) =>
      why is CannotDraw && why.isNewer ? 'A newer version of Noted made this chart filter.' : why.text ?? '';

  // Without a page: what is stored, and no value of the source.
  static String _summary(SlicerData data) => switch (data.pick) {
    _ when data.field == null => 'No field is picked.',
    PickAll() => 'Nothing is picked.',
    PickNone() => 'Nothing passes.',
    PickValues(:final values) => values.length == 1 ? '1 value is picked.' : '${values.length} values are picked.',
    PickRange() => 'A range is picked.',
  };
}
