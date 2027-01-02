// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

part of 'menu_bar.dart';

/// A solid 2px `accent` outline, inside the bounds, around the button built by
/// [builder] while that button's own node has keyboard focus. Drawn here rather
/// than as the button's border, which came out as a 1px pale line at run time
/// (N7 needs 3:1). [focusNode] is used when given, else one is made.
class _FocusRing extends StatefulWidget {
  const _FocusRing({this.focusNode, required this.builder});

  final FocusNode? focusNode;
  final Widget Function(FocusNode node) builder;

  @override
  State<_FocusRing> createState() => _FocusRingState();
}

class _FocusRingState extends State<_FocusRing> {
  FocusNode? _own;

  FocusNode get _node => widget.focusNode ?? (_own ??= FocusNode(debugLabel: 'menu item'));

  @override
  void initState() {
    super.initState();
    _node.addListener(_changed);
  }

  @override
  void didUpdateWidget(_FocusRing old) {
    super.didUpdateWidget(old);
    if (old.focusNode != widget.focusNode) {
      (old.focusNode ?? _own)?.removeListener(_changed);
      _node.addListener(_changed);
    }
  }

  @override
  void dispose() {
    _node.removeListener(_changed);
    _own?.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final ringed =
        _node.hasPrimaryFocus && FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
    return DecoratedBox(
      // No key that changes with focus: that would rebuild the button's subtree
      // (and a submenu's anchor) each time the ring comes and goes.

      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        border: ringed
            ? Border.fromBorderSide(BorderSide(color: Theme.of(context).colorScheme.primary, width: 2))
            : null,
        borderRadius: NotedMetrics.of(context).borderMd,
      ),
      child: widget.builder(_node),
    );
  }
}
