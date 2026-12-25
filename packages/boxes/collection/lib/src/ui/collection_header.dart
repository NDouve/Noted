// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../collection_model.dart';

/// The key of the search field.
const Key collectionSearchKey = ValueKey('collection-search');

/// Below this width the header has one line for the views or the search, and
/// the view's buttons go into one menu.
const double collectionNarrowWidth = 400;

/// The views of a box, its search and its record count, over the records.
///
/// [actions] are the shown view's own buttons (filter, sort, fields), between
/// the search and the count.
class CollectionHeader extends StatefulWidget {
  const CollectionHeader({
    super.key,
    required this.views,
    required this.shown,
    required this.count,
    required this.total,
    required this.search,
    required this.onShow,
    this.onSearch,
    this.onSearchLeft,
    this.onAdd,
    this.onRename,
    this.onMove,
    this.onMenu,
    this.actions = const [],
  });

  final List<CollectionView> views;

  /// The id of the view that shows.
  final String shown;

  /// How many records show, of [total].
  final int count;
  final int total;

  /// The text searched for.
  final String search;
  final ValueChanged<String> onShow;

  /// Searches; null in a picture, which has no search field.
  final ValueChanged<String>? onSearch;

  /// Enter or Escape in the search: the keyboard goes back to the records.
  final VoidCallback? onSearchLeft;

  /// This and the next ones are null in a view.
  final VoidCallback? onAdd;
  final ValueChanged<String>? onRename;

  /// Moves the view [id] to the place of the view [to].
  final void Function(String id, String to)? onMove;

  /// Opens the menu of the view that shows, below [at] (global).
  final ValueChanged<Rect>? onMenu;
  final List<Widget> actions;

  /// The height of the header for [context].
  static double heightOf(BuildContext context) {
    final metrics = NotedMetrics.of(context);
    return math.max(metrics.touch ? metrics.touchTarget : 32, MediaQuery.textScalerOf(context).scale(16) + 14) + 1;
  }

  @override
  State<CollectionHeader> createState() => _CollectionHeaderState();
}

/// A view tab that is dragged; its own type, because page rows drag a String.
final class _ViewDrag {
  const _ViewDrag(this.id);

  final String id;
}

class _CollectionHeaderState extends State<CollectionHeader> {
  late final TextEditingController _search = TextEditingController(text: widget.search);
  final FocusNode _searchFocus = FocusNode(debugLabel: 'Collection search');
  Timer? _wait;

  // The search has the line of a narrow header.
  bool _isOpen = false;

  // Every key pressed would search all records.
  static const Duration _pause = Duration(milliseconds: 150);

  @override
  void didUpdateWidget(CollectionHeader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.search != widget.search && !(_wait?.isActive ?? false) && _search.text != widget.search) {
      _search.text = widget.search;
    }
  }

  @override
  void dispose() {
    _wait?.cancel();
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _typed(String text) {
    _wait?.cancel();
    _wait = Timer(_pause, () => widget.onSearch?.call(text));
    setState(() {});
  }

  void _searchNow() {
    _wait?.cancel();
    widget.onSearch?.call(_search.text);
  }

  void _clear() {
    _search.clear();
    _searchNow();
    setState(() => _isOpen = false);
    widget.onSearchLeft?.call();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      height: CollectionHeader.heightOf(context),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        border: Border(bottom: BorderSide(color: scheme.outlineVariant)),
      ),
      child: LayoutBuilder(
        builder: (context, box) {
          final narrow = box.maxWidth < collectionNarrowWidth;
          final searching = narrow && (_isOpen || widget.search.isNotEmpty);
          return Row(
            children: [
              Expanded(child: searching ? _searchField(context) : _tabs(context)),
              if (widget.onSearch != null && !narrow) SizedBox(width: 180, child: _searchField(context)),
              if (widget.onSearch != null && narrow && !searching)
                _button(context, 'Search records', Icons.search_rounded, const ValueKey('collection-open-search'), () {
                  setState(() => _isOpen = true);
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) _searchFocus.requestFocus();
                  });
                }),
              ...widget.actions,
              _count(context),
            ],
          );
        },
      ),
    );
  }

  Widget _count(BuildContext context) {
    final metrics = NotedMetrics.of(context);
    final text = widget.count == widget.total ? '${widget.total}' : '${widget.count} of ${widget.total}';
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: metrics.space2),
      child: Semantics(
        label: widget.total == 1 && widget.count == 1 ? '1 record' : '$text records',
        excludeSemantics: true,
        child: Text(
          text,
          key: const ValueKey('collection-count'),
          style: NotedTypography.of(context).small.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
      ),
    );
  }

  Widget _searchField(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final type = NotedTypography.of(context), metrics = NotedMetrics.of(context);
    return Row(
      children: [
        SizedBox(width: metrics.space2),
        Icon(Icons.search_rounded, size: 16, color: scheme.onSurfaceVariant),
        SizedBox(width: metrics.space1),
        Expanded(
          child: Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onKeyEvent: (_, event) {
              if (event is! KeyDownEvent || event.logicalKey != LogicalKeyboardKey.escape) {
                return KeyEventResult.ignored;
              }
              _clear();
              return KeyEventResult.handled;
            },
            child: TextField(
              key: collectionSearchKey,
              controller: _search,
              focusNode: _searchFocus,
              style: type.small.copyWith(color: scheme.onSurface),
              decoration: InputDecoration(
                isCollapsed: true,
                filled: false,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                hintText: 'Search',
                hintStyle: type.small.copyWith(color: scheme.onSurfaceVariant),
              ),
              onTapOutside: (_) {},
              onChanged: _typed,
              onEditingComplete: () {
                _searchNow();
                widget.onSearchLeft?.call();
              },
            ),
          ),
        ),
        if (_search.text.isNotEmpty || _isOpen)
          _button(context, 'Clear search', Icons.close_rounded, const ValueKey('collection-clear-search'), _clear),
      ],
    );
  }

  Widget _button(BuildContext context, String label, IconData icon, Key key, VoidCallback onTap) {
    final metrics = NotedMetrics.of(context);
    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        label: label,
        child: InkWell(
          key: key,
          canRequestFocus: false,
          onTap: onTap,
          child: SizedBox(
            width: metrics.touch ? metrics.touchTarget : 28,
            height: double.infinity,
            child: Icon(icon, size: 16, color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
        ),
      ),
    );
  }

  Widget _tabs(BuildContext context) {
    final add = widget.onAdd;
    return ListView(
      scrollDirection: Axis.horizontal,
      children: [
        for (final view in widget.views) _tab(context, view),
        if (add != null)
          _button(context, 'Add table view', Icons.add_rounded, const ValueKey('collection-add-view'), add),
      ],
    );
  }

  Widget _tab(BuildContext context, CollectionView view) {
    final scheme = Theme.of(context).colorScheme;
    final type = NotedTypography.of(context), metrics = NotedMetrics.of(context);
    final shown = view.id == widget.shown, menu = widget.onMenu, move = widget.onMove;
    final plain = GestureDetector(
      onTapDown: (_) => widget.onShow(view.id),
      onDoubleTap: widget.onRename == null ? null : () => widget.onRename!(view.id),
      child: Semantics(
        button: true,
        selected: shown,
        label: 'View ${view.name}',
        excludeSemantics: true,
        onTap: () => widget.onShow(view.id),
        child: Container(
          key: ValueKey('collection-view-${view.id}'),
          constraints: const BoxConstraints(minWidth: 48, maxWidth: 180),
          padding: EdgeInsets.symmetric(horizontal: metrics.space3),
          decoration: BoxDecoration(
            color: shown ? scheme.surface : null,
            border: Border(bottom: BorderSide(color: shown ? scheme.primary : Colors.transparent, width: 2)),
          ),
          child: Center(
            widthFactor: 1,
            child: Text(
              view.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: type.small.copyWith(
                color: shown ? scheme.onSurface : scheme.onSurfaceVariant,
                fontWeight: shown ? FontWeight.w600 : null,
              ),
            ),
          ),
        ),
      ),
    );
    Widget tab = plain;
    if (move != null) {
      tab = DragTarget<_ViewDrag>(
        onWillAcceptWithDetails: (details) =>
            details.data.id != view.id && widget.views.any((of) => of.id == details.data.id),
        onAcceptWithDetails: (details) => move(details.data.id, view.id),
        builder: (context, over, _) => DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(color: over.isEmpty ? null : scheme.primary.withValues(alpha: 0.12)),
          child: Draggable<_ViewDrag>(
            data: _ViewDrag(view.id),
            axis: Axis.horizontal,
            feedback: Material(
              color: scheme.surface,
              elevation: 2,
              child: Padding(
                padding: EdgeInsets.all(metrics.space1),
                child: Text(view.name, style: type.small.copyWith(color: scheme.onSurface)),
              ),
            ),
            child: plain,
          ),
        ),
      );
    }
    if (!shown || menu == null) return tab;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        tab,
        Builder(
          builder: (context) =>
              _button(context, 'View menu', Icons.expand_more_rounded, const ValueKey('collection-view-menu'), () {
                final box = context.findRenderObject()! as RenderBox;
                menu(box.localToGlobal(Offset.zero) & box.size);
              }),
        ),
      ],
    );
  }
}
