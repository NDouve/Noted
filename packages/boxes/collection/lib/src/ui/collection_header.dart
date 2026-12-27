// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/editor_helpers.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../collection_model.dart';

/// The key of the search field.
const Key collectionSearchKey = ValueKey('collection-search');

/// Below this width the header has one line for the views or the search, and
/// the buttons go into one menu. It follows the text size and touch.
const double collectionNarrowWidth = 400;

/// A button of the shown view: its filter, sort or fields. [count] is how much
/// of it is set; over 0 the button is marked, with the count, and [state] says
/// it in words. Without [hasCount] only the mark shows.
typedef HeaderAction = ({
  String id,
  String label,
  IconData icon,
  int count,
  bool hasCount,
  String state,
  VoidCallback onTap,
});

/// The views of a box, its search and its record count, over the records.
///
/// [actions] are between the search and the count, or in the menu that [onMore]
/// opens when the box is narrow. That menu is there too when not all views fit.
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
    this.onMore,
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

  /// Offers the kinds of a new view, below a place (global). This and the next
  /// ones are null in a view.
  final ValueChanged<Rect>? onAdd;
  final ValueChanged<String>? onRename;

  /// Moves the view [id] to the place of the view [to].
  final void Function(String id, String to)? onMove;

  /// Opens the menu of the view that shows, below [at] (global).
  final ValueChanged<Rect>? onMenu;

  /// Opens the one menu of a header that is narrow or can't show all views,
  /// below a place (global): the search ([CollectionHeaderState.openSearch]),
  /// [actions], the views, and the view's and the headings' menus.
  final ValueChanged<Rect>? onMore;
  final List<HeaderAction> actions;

  /// The height of the header for [context].
  static double heightOf(BuildContext context) {
    final metrics = NotedMetrics.of(context);
    return math.max(metrics.touch ? metrics.touchTarget : 32, MediaQuery.textScalerOf(context).scale(16) + 14) + 1;
  }

  @override
  State<CollectionHeader> createState() => CollectionHeaderState();
}

/// A view tab that is dragged; its own type, because page rows drag a String.
final class _ViewDrag {
  const _ViewDrag(this.id);

  final String id;
}

/// Lets Tab reach [child], with a ring around it then; Enter and Space are
/// [onTap]. A click leaves the keyboard where it is. For a screen reader it is
/// a button with [label], and nothing in [child] is there.
class _TabStop extends StatefulWidget {
  const _TabStop({required this.label, this.selected, required this.onTap, required this.child});

  final String label;
  final bool? selected;
  final VoidCallback onTap;
  final Widget child;

  @override
  State<_TabStop> createState() => _TabStopState();
}

class _TabStopState extends State<_TabStop> {
  bool _hasRing = false;
  bool _hasFocus = false;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    button: true,
    selected: widget.selected,
    focusable: true,
    focused: _hasFocus,
    label: widget.label,
    excludeSemantics: true,
    onTap: widget.onTap,
    child: FocusableActionDetector(
      includeFocusSemantics: false,
      onFocusChange: (has) => setState(() => _hasFocus = has),
      onShowFocusHighlight: (shows) => setState(() => _hasRing = shows),
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) => widget.onTap()),
      },
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          border: _hasRing ? Border.all(color: Theme.of(context).colorScheme.primary, width: 2) : null,
        ),
        child: widget.child,
      ),
    ),
  );
}

class CollectionHeaderState extends State<CollectionHeader> {
  late final TextEditingController _search = TextEditingController(text: widget.search);
  final FocusNode _searchFocus = FocusNode(debugLabel: 'Collection search');
  Timer? _wait;

  final ScrollController _tabScroll = ScrollController();
  final Map<String, GlobalKey> _tabKeys = {};
  List<Object?>? _tabShownFor;

  // Where the row of tabs is cut, and whether they need a menu as they don't fit.
  ({bool left, bool right, bool menu}) _tabsCut = (left: false, right: false, menu: false);

  // The search has the line of a narrow header.
  bool _isOpen = false;

  // Every key pressed would search all records.
  static const Duration _pause = Duration(milliseconds: 150);

  @override
  void didUpdateWidget(CollectionHeader oldWidget) {
    super.didUpdateWidget(oldWidget);
    _tabKeys.removeWhere((id, _) => widget.views.every((view) => view.id != id));
    if (oldWidget.search != widget.search && !(_wait?.isActive ?? false) && _search.text != widget.search) {
      _search.text = widget.search;
    }
  }

  @override
  void dispose() {
    _wait?.cancel();
    _search.dispose();
    _searchFocus.dispose();
    _tabScroll.dispose();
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

  /// Gives the search the keyboard, and the line of a narrow header. A text
  /// that is there is selected, so typing replaces it.
  void openSearch() {
    setState(() {
      _isOpen = true;
      _isOpening = true;
      _wasTyped = false;
    });
    _search.selection = TextSelection(baseOffset: 0, extentOffset: _search.text.length);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_isOpening) return;
      _isOpening = false;
      _searchFocus.requestFocus();
    });
  }

  /// Whether the search was asked for and doesn't have the keyboard yet.
  bool get isOpening => _isOpening;
  bool _isOpening = false;

  // Text typed before then, which getting the keyboard mustn't select.
  bool _wasTyped = false;

  /// A key that arrived while [isOpening]: it does what it does in the search.
  KeyEventResult earlyKey(KeyEvent event, HardwareKeyboard keys) {
    final before = _search.text;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.escape:
        _isOpening = false;
        _clear();
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter:
        _isOpening = false;
        _searchDone();
      default:
        if (!editEarly(_search, event, keys)) return KeyEventResult.ignored;
        if (_search.text != before) _typed(_search.text);
        setState(() => _wasTyped = true);
    }
    return KeyEventResult.handled;
  }

  void _searchDone() {
    _searchNow();
    // Without a text the views have the line again.
    if (_search.text.isEmpty) setState(() => _isOpen = false);
    widget.onSearchLeft?.call();
  }

  static double _narrowWidth(BuildContext context) =>
      collectionNarrowWidth *
      (NotedMetrics.of(context).touch ? 1.2 : 1) *
      (MediaQuery.textScalerOf(context).scale(100) / 100).clamp(1, 1.5);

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
          final narrow = box.maxWidth < _narrowWidth(context);
          final searching = narrow && (_isOpen || widget.search.isNotEmpty);
          return Row(
            children: [
              Expanded(child: searching ? _searchField(context) : _tabs(context, narrow: narrow)),
              if (widget.onMore case final more? when !narrow && _tabsCut.menu) _more(context, more, isMarked: false),
              if (widget.onSearch != null && !narrow)
                SizedBox(width: (box.maxWidth * 0.28).clamp(90, 180), child: _searchField(context)),
              if (!narrow)
                for (final action in widget.actions) _action(context, action)
              else if (widget.onMore case final more?)
                _more(context, more)
              else if (widget.onSearch != null && !searching)
                _button(
                  context,
                  'Search records',
                  Icons.search_rounded,
                  const ValueKey('collection-open-search'),
                  openSearch,
                ),
              _count(context),
            ],
          );
        },
      ),
    );
  }

  Widget _count(BuildContext context) {
    final metrics = NotedMetrics.of(context);
    final all = widget.total == 1 ? '1 record' : '${widget.total} records';
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: metrics.space2),
      child: Semantics(
        container: true,
        label: widget.count == widget.total ? all : '${widget.count} of $all',
        excludeSemantics: true,
        child: Text(
          widget.count == widget.total ? all : '${widget.count} of ${widget.total}',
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
            onFocusChange: (has) {
              if (!has && _wasTyped) setState(() => _wasTyped = false);
            },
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
              selectAllOnFocus: _wasTyped ? false : null,
              onEditingComplete: _searchDone,
            ),
          ),
        ),
        if (_search.text.isNotEmpty || _isOpen)
          _button(context, 'Clear search', Icons.close_rounded, const ValueKey('collection-clear-search'), _clear),
      ],
    );
  }

  static double _buttonSize(BuildContext context) {
    final metrics = NotedMetrics.of(context);
    return metrics.touch ? metrics.touchTarget : 28;
  }

  // [count] over 0 marks the button.
  Widget _button(
    BuildContext context,
    String label,
    IconData icon,
    Key key,
    VoidCallback onTap, {
    int count = 0,
    bool showsCount = false,
  }) {
    final metrics = NotedMetrics.of(context), scheme = Theme.of(context).colorScheme;
    final isSet = count > 0;
    final size = _buttonSize(context);
    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      child: _TabStop(
        label: label,
        onTap: onTap,
        child: InkWell(
          key: key,
          canRequestFocus: false,
          onTap: onTap,
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: size, minHeight: double.infinity),
            child: Center(
              widthFactor: 1,
              child: Container(
                padding: EdgeInsets.symmetric(horizontal: metrics.space1, vertical: 2),
                decoration: BoxDecoration(
                  color: isSet ? scheme.primaryContainer : null,
                  borderRadius: metrics.borderSm,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 16, color: isSet ? scheme.onPrimaryContainer : scheme.onSurfaceVariant),
                    if (isSet && showsCount)
                      Text(
                        '$count',
                        style: NotedTypography.of(
                          context,
                        ).small.copyWith(color: scheme.onPrimaryContainer, fontWeight: FontWeight.w600),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // A button that opens a menu below itself.
  Widget _menuButton(String label, IconData icon, Key key, ValueChanged<Rect> open, {int count = 0}) => Builder(
    builder: (context) => _button(context, label, icon, key, () {
      final box = context.findRenderObject()! as RenderBox;
      open(box.localToGlobal(Offset.zero) & box.size);
    }, count: count),
  );

  Widget _action(BuildContext context, HeaderAction action) => _button(
    context,
    action.count == 0 ? action.label : '${action.label}: ${action.state}',
    action.icon,
    ValueKey('collection-${action.id}'),
    action.onTap,
    count: action.count,
    showsCount: action.hasCount,
  );

  // It is marked when anything in it is, unless that has a button beside it.
  Widget _more(BuildContext context, ValueChanged<Rect> open, {bool isMarked = true}) {
    final set = widget.actions.where((action) => isMarked && action.count > 0);
    final states = set.map((action) => '${action.label}: ${action.state}').join(', ');
    return _menuButton(
      states.isEmpty ? 'Search and view' : 'Search and view. $states',
      Icons.more_horiz_rounded,
      const ValueKey('collection-more'),
      open,
      count: set.length,
    );
  }

  Widget _tabs(BuildContext context, {required bool narrow}) {
    final add = widget.onAdd;
    return LayoutBuilder(
      builder: (context, box) {
        _showTab([
          widget.shown,
          widget.onMenu != null && !narrow,
          box.maxWidth,
          for (final view in widget.views) ...[view.id, view.name],
        ]);
        // The menu takes its width from the tabs. They are as wide without it,
        // or they would fit and not fit in turn.
        final menu = narrow || widget.onMore == null ? 0.0 : _buttonSize(context);
        final room = box.maxWidth - (_tabsCut.menu ? 0 : menu);
        return NotificationListener<ScrollMetricsNotification>(
          onNotification: (note) => _tabsMoved(note.metrics, menu),
          child: NotificationListener<ScrollNotification>(
            onNotification: (note) => _tabsMoved(note.metrics, menu),
            child: Stack(
              fit: StackFit.expand,
              children: [
                SingleChildScrollView(
                  controller: _tabScroll,
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final view in widget.views)
                        KeyedSubtree(
                          key: _tabKeys.putIfAbsent(view.id, GlobalKey.new),
                          child: _tab(context, view, narrow: narrow, room: room),
                        ),
                      if (add != null && !narrow)
                        _menuButton('Add view', Icons.add_rounded, const ValueKey('collection-add-view'), add),
                    ],
                  ),
                ),
                if (_tabsCut.left) _fade(context, isLeft: true),
                if (_tabsCut.right) _fade(context, isLeft: false),
              ],
            ),
          ),
        );
      },
    );
  }

  // The tabs go on past this edge of their row.
  Widget _fade(BuildContext context, {required bool isLeft}) {
    final color = Theme.of(context).colorScheme.surfaceContainerLow;
    final colors = [color, color.withValues(alpha: 0)];
    return Positioned(
      key: ValueKey('collection-tabs-cut-${isLeft ? 'left' : 'right'}'),
      left: isLeft ? 0 : null,
      right: isLeft ? null : 0,
      top: 0,
      bottom: 0,
      width: NotedMetrics.of(context).space3,
      child: IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(gradient: LinearGradient(colors: isLeft ? colors : colors.reversed.toList())),
        ),
      ),
    );
  }

  // [menu] is the width of the button that is there while not all tabs fit.
  bool _tabsMoved(ScrollMetrics tabs, double menu) {
    final all = tabs.maxScrollExtent + tabs.viewportDimension;
    final cut = (
      left: tabs.extentBefore > 0.5,
      right: tabs.extentAfter > 0.5,
      menu: all > tabs.viewportDimension + (_tabsCut.menu ? menu : 0) + 0.5,
    );
    if (cut != _tabsCut) {
      // Notifications can arrive during layout.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && cut != _tabsCut) setState(() => _tabsCut = cut);
      });
      WidgetsBinding.instance.scheduleFrame();
    }
    return false;
  }

  // Brings the shown view's tab and its menu into view when one of [now]
  // changes, or the tabs are back after a search; the user scrolls them
  // otherwise.
  void _showTab(List<Object?> now) {
    if (_tabScroll.hasClients && listEquals(now, _tabShownFor)) return;
    _tabShownFor = now;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final tab = _tabKeys[widget.shown]?.currentContext?.findRenderObject();
      if (!mounted || tab == null || !_tabScroll.hasClients) return;
      for (final policy in const [
        ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        ScrollPositionAlignmentPolicy.keepVisibleAtStart,
      ]) {
        unawaited(_tabScroll.position.ensureVisible(tab, alignmentPolicy: policy));
      }
    });
  }

  // [room] is the width of all tabs together: a wider one is cut with an ellipsis.
  Widget _tab(BuildContext context, CollectionView view, {required bool narrow, required double room}) {
    final scheme = Theme.of(context).colorScheme;
    final type = NotedTypography.of(context), metrics = NotedMetrics.of(context);
    final shown = view.id == widget.shown, menu = widget.onMenu, move = widget.onMove;
    final hasMenu = shown && menu != null && !narrow;
    final most = math.max(48.0, room - (hasMenu ? _buttonSize(context) : 0));
    final plain = GestureDetector(
      excludeFromSemantics: true,
      onTapDown: (_) => widget.onShow(view.id),
      onDoubleTap: widget.onRename == null ? null : () => widget.onRename!(view.id),
      child: _TabStop(
        label: 'View ${view.name}',
        selected: shown,
        onTap: () => widget.onShow(view.id),
        child: Container(
          key: ValueKey('collection-view-${view.id}'),
          constraints: BoxConstraints(minWidth: 48, maxWidth: math.min(180, most)),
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
    // A row in any case, so a tab keeps the keyboard when it is chosen.
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        tab,
        if (hasMenu) _menuButton('View menu', Icons.expand_more_rounded, const ValueKey('collection-view-menu'), menu),
      ],
    );
  }
}
