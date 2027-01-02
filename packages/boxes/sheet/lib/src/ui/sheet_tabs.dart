// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../sheet_model.dart';

/// The height of the sheet tabs; on touch it is the touch target's.
const double sheetTabsHeight = 28;

/// The key of the field that renames a sheet.
const Key sheetNameFieldKey = ValueKey('sheet-name-field');

/// The key of the button that adds a sheet.
const Key sheetAddKey = ValueKey('sheet-add');

/// The sheets of a box, below its grid. While it is worked in, a tab is
/// renamed by a double click and moved by dragging it.
class SheetTabs extends StatelessWidget {
  const SheetTabs({
    super.key,
    required this.sheets,
    required this.shown,
    required this.onShow,
    required this.name,
    required this.nameRegion,
    this.renaming,
    this.onRename,
    this.onRenamed,
    this.onNameFocused,
    this.onMove,
    this.onAdd,
  });

  final List<Worksheet> sheets;

  /// The place of the sheet the grid shows.
  final int shown;
  final ValueChanged<int> onShow;

  /// The id of the sheet whose name is being changed.
  final String? renaming;

  /// The text typed for that name.
  final TextEditingController name;

  /// The tap region of the grid: a press there ends the renaming itself, and
  /// mustn't take the keyboard from the field on its way to the grid.
  final Object nameRegion;

  /// A sheet's name is to be changed. This and the next ones are null in a view.
  final ValueChanged<int>? onRename;

  /// The renaming is to end, with [name] to be written or not. It returns false
  /// when the field stays: `entered` with Enter, and the name isn't taken.
  final bool Function({required bool write, bool entered})? onRenamed;

  /// The field of the name got the keyboard.
  final VoidCallback? onNameFocused;
  final void Function(int sheet, int to)? onMove;
  final VoidCallback? onAdd;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final type = NotedTypography.of(context);
    final metrics = NotedMetrics.of(context);
    // With the line above them, so the tabs themselves are a whole target.
    final height = metrics.touch ? metrics.touchTarget + 1 : sheetTabsHeight;
    final add = onAdd;
    return Container(
      height: height,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        border: Border(top: BorderSide(color: scheme.outlineVariant)),
      ),
      child: Row(
        children: [
          Expanded(
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              // All tabs are built while one is renamed: its field has to be
              // there to get the keyboard and be scrolled to.
              scrollCacheExtent: renaming == null ? null : const ScrollCacheExtent.pixels(1e9),
              itemCount: sheets.length,
              // The field stays the same one when its sheet is moved.
              findChildIndexCallback: (key) {
                final at = sheets.indexWhere((sheet) => ValueKey(sheet.id) == key);
                return at < 0 ? null : at;
              },
              itemBuilder: (context, i) {
                final sheet = sheets[i];
                if (renaming == sheet.id && onRenamed != null) {
                  return _NameField(
                    key: ValueKey(sheet.id),
                    text: name,
                    region: nameRegion,
                    onFocused: onNameFocused,
                    onDone: onRenamed!,
                  );
                }
                Widget tab = Semantics(
                  button: true,
                  selected: i == shown,
                  label: 'Sheet ${sheet.name}',
                  excludeSemantics: true,
                  onTap: () => onShow(i),
                  child: Container(
                    key: ValueKey('sheet-tab-$i'),
                    constraints: const BoxConstraints(minWidth: 48, maxWidth: 180),
                    padding: EdgeInsets.symmetric(horizontal: metrics.space3),
                    decoration: BoxDecoration(
                      color: i == shown ? scheme.surface : null,
                      border: Border(
                        right: BorderSide(color: scheme.outlineVariant),
                        bottom: BorderSide(color: i == shown ? scheme.primary : Colors.transparent, width: 2),
                      ),
                    ),
                    child: Center(
                      widthFactor: 1,
                      child: Text(
                        sheet.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: type.small.copyWith(
                          color: i == shown ? scheme.onSurface : scheme.onSurfaceVariant,
                          fontWeight: i == shown ? FontWeight.w600 : null,
                        ),
                      ),
                    ),
                  ),
                );
                tab = GestureDetector(
                  onTapDown: (_) => onShow(i),
                  onDoubleTap: onRename == null ? null : () => onRename!(i),
                  child: tab,
                );
                if (onMove == null) return tab;
                return DragTarget<int>(
                  onWillAcceptWithDetails: (details) => details.data != i,
                  onAcceptWithDetails: (details) => onMove!(details.data, i),
                  builder: (context, over, _) => DecoratedBox(
                    position: DecorationPosition.foreground,
                    decoration: BoxDecoration(color: over.isEmpty ? null : scheme.primary.withValues(alpha: 0.12)),
                    child: Draggable<int>(
                      data: i,
                      axis: Axis.horizontal,
                      feedback: Material(
                        color: scheme.surface,
                        elevation: 2,
                        child: Padding(
                          padding: EdgeInsets.all(metrics.space1),
                          child: Text(sheet.name, style: type.small.copyWith(color: scheme.onSurface)),
                        ),
                      ),
                      child: tab,
                    ),
                  ),
                );
              },
            ),
          ),
          if (add != null)
            SizedBox.square(
              dimension: height,
              child: NotedTooltip(
                message: 'Add sheet',
                child: Semantics(
                  button: true,
                  label: 'Add sheet',
                  child: InkWell(
                    key: sheetAddKey,
                    canRequestFocus: false,
                    onTap: add,
                    child: Icon(Icons.add_rounded, size: 16, color: scheme.onSurfaceVariant),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _NameField extends StatefulWidget {
  const _NameField({
    super.key,
    required this.text,
    required this.region,
    required this.onFocused,
    required this.onDone,
  });

  final TextEditingController text;
  final Object region;
  final VoidCallback? onFocused;
  final bool Function({required bool write, bool entered}) onDone;

  @override
  State<_NameField> createState() => _NameFieldState();
}

class _NameFieldState extends State<_NameField> {
  final FocusNode _focus = FocusNode(debugLabel: 'Sheet name');
  bool _done = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_focusChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _focus.requestFocus();
      // Only the tabs scroll to it.
      final tabs = Scrollable.of(context).position, field = context.findRenderObject()!;
      tabs.ensureVisible(field, alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
      tabs.ensureVisible(field, alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart);
    });
  }

  bool _had = false;

  void _focusChanged() {
    if (_focus.hasFocus) {
      _had = true;
      widget.onFocused?.call();
    } else if (_had) {
      _end(write: true);
    }
  }

  void _end({required bool write, bool entered = false}) {
    if (_done) return;
    _done = true;
    _done = widget.onDone(write: write, entered: entered);
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: (_, event) {
      if (event is! KeyDownEvent || event.logicalKey != LogicalKeyboardKey.escape) return KeyEventResult.ignored;
      _end(write: false);
      return KeyEventResult.handled;
    },
    child: SizedBox(
      width: 140,
      child: TextField(
        key: sheetNameFieldKey,
        controller: widget.text,
        focusNode: _focus,
        groupId: widget.region,
        // What was typed before it had the keyboard stays unselected.
        selectAllOnFocus: false,
        style: NotedTypography.of(context).small.copyWith(color: Theme.of(context).colorScheme.onSurface),
        decoration: const InputDecoration(isCollapsed: true, contentPadding: EdgeInsets.all(6)),
        onEditingComplete: () => _end(write: true, entered: true),
      ),
    ),
  );
}
