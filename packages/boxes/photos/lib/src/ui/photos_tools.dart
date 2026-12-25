// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../../photos_model.dart';
import 'active_photos.dart';
import 'photos_keys.dart';
import 'photos_look.dart';
import 'photos_machine.dart';
import 'photos_module.dart';
import 'photos_session.dart';

/// The ids of the module's commands.
abstract final class PhotosCommandIds {
  static const String _prefix = 'noted.photos';

  /// Adds a Photo comparison box.
  static const String insert = '$_prefix.insert';

  static String tool(PhotosTool tool) => '$_prefix.${tool.name}';

  static const String addPhotos = '$_prefix.addPhotos';
  static const String previousPhoto = '$_prefix.previousPhoto';
  static const String nextPhoto = '$_prefix.nextPhoto';
  static const String deletePhoto = '$_prefix.deletePhoto';
  static const String clearScale = '$_prefix.clearScale';

  /// The menu of the colors, and what is in it.
  static const String color = '$_prefix.color';
  static String colorOf(MarkColor color) => '$_prefix.color.${color.name}';

  /// The menu of the units, and what is in it.
  static const String unit = '$_prefix.unit';
  static String unitOf(PhotosUnit unit) => '$_prefix.unit.${unit.id}';

  static const String editLabel = '$_prefix.editLabel';
  static const String follow = '$_prefix.follow';
  static const String unfollow = '$_prefix.unfollow';
  static const String delete = '$_prefix.delete';
  static const String selectAll = '$_prefix.selectAll';
  static const String selectSeveral = '$_prefix.selectSeveral';
  static String mode(CompareMode mode) => '$_prefix.${mode.name}';
  static const String swap = '$_prefix.swap';
  static const String otherSide = '$_prefix.otherSide';
  static const String lineUp = '$_prefix.lineUp';
  static const String resetLineUp = '$_prefix.resetLineUp';
  static const String details = '$_prefix.details';
  static const String zoomOut = '$_prefix.zoomOut';
  static const String zoomIn = '$_prefix.zoomIn';
  static const String fit = '$_prefix.fit';
}

const Map<PhotosTool, (String, IconData)> _tools = {
  PhotosTool.select: ('Select marks', Icons.highlight_alt_rounded),
  PhotosTool.pin: ('Numbered pin', Icons.pin_drop_outlined),
  PhotosTool.arrow: ('Arrow', Icons.arrow_outward_rounded),
  PhotosTool.line: ('Line', Icons.horizontal_rule_rounded),
  PhotosTool.outline: ('Outline', Icons.gesture_rounded),
  PhotosTool.text: ('Text on the photo', Icons.title_rounded),
  PhotosTool.setScale: ('Set scale', Icons.straighten_rounded),
  PhotosTool.pan: ('Pan the photo', Icons.back_hand_outlined),
};

/// How each way to show the photos looks in a menu and the toolbar.
const Map<CompareMode, (String, IconData)> photosModes = {
  CompareMode.single: ('One photo', Icons.crop_original_rounded),
  CompareMode.sideBySide: ('Side by side', Icons.vertical_split_outlined),
  CompareMode.slider: ('Slider', Icons.compare_rounded),
  CompareMode.overlay: ('Overlay', Icons.opacity_rounded),
};

/// What a kind of mark is shown with.
IconData markIcon(MarkKind kind) => _tools.entries.firstWhere((entry) => entry.key.kind == kind).value.$2;

/// The module's commands (Box API 0.4). Each does what the box that is edited
/// has a method for, as the keys of the photo and the details panel do. Those
/// keys are taken there (`photos_keys.dart`): the canvas runs no command by its
/// shortcut while a box is edited, so a key does nothing twice, and nothing in a
/// text field. A shortcut here is for the tooltip and the list of shortcuts.
List<Command> photosCommands(PhotosModule module, CommandHost host) {
  final canvas = host.controller, active = module.active;
  ActivePhotos? target() {
    final box = active.box;
    return !canvas.readOnly && identical(box?.canvas, canvas) ? box : null;
  }

  final listenable = Listenable.merge([canvas, active]);
  final isMac = defaultTargetPlatform == TargetPlatform.macOS;
  Command command(
    String id,
    String label,
    IconData icon,
    void Function(ActivePhotos box) run, {
    bool Function(ActivePhotos box)? when,
    bool Function(ActivePhotos box)? checked,
    LogicalKeyboardKey? key,
    bool hasControl = false,
    List<SingleActivator> more = const [],
    List<String> menu = const [],
    Widget Function(BuildContext context, bool checked)? iconBuilder,
  }) => Command(
    iconBuilder: iconBuilder,
    id: id,
    label: label,
    icon: icon,
    shortcut: key == null ? null : SingleActivator(key, control: hasControl),
    alternateShortcuts: [if (key != null && hasControl && isMac) SingleActivator(key, meta: true), ...more],
    menu: menu,
    enabled: () => switch (target()) {
      null => false,
      final box => when?.call(box) ?? true,
    },
    checked: checked == null
        ? null
        : () => switch (target()) {
            null => false,
            final box => checked(box),
          },
    listenable: listenable,
    invoke: () {
      if (target() case final box?) run(box);
    },
  );

  final modeKeys = {for (final MapEntry(:key, :value) in photosModeKeys.entries) value: key};
  final toolKeys = {for (final MapEntry(:key, :value) in photosToolKeys.entries) value: key};
  bool hasPhoto(ActivePhotos box) => box.photo != null;
  bool isComparing(ActivePhotos box) => box.mode != CompareMode.single;
  return [
    Command(
      id: PhotosCommandIds.insert,
      label: 'Photo comparison',
      icon: Icons.photo_library_outlined,
      text: () => 'Photo comparison',
      enabled: () => !canvas.readOnly,
      listenable: canvas,
      invoke: () => insertPhotosBox(canvas, host.viewCentre, module.codec),
    ),
    for (final MapEntry(key: tool, value: (label, icon)) in _tools.entries)
      command(
        PhotosCommandIds.tool(tool),
        label,
        icon,
        (box) => box.setTool(tool),
        when: hasPhoto,
        checked: (box) => box.tool == tool,
        key: toolKeys[tool],
      ),
    for (final MapEntry(key: mode, value: (label, icon)) in photosModes.entries)
      command(
        PhotosCommandIds.mode(mode),
        label,
        icon,
        (box) => box.setMode(mode),
        when: (box) => mode == CompareMode.single ? hasPhoto(box) : box.canCompare,
        checked: (box) => box.mode == mode,
        key: modeKeys[mode],
      ),
    command(
      PhotosCommandIds.swap,
      'Swap Before and After',
      Icons.swap_horiz_rounded,
      (box) => box.swap(),
      when: isComparing,
      key: photosSwapKey,
    ),
    command(
      PhotosCommandIds.otherSide,
      'Work on the other photo',
      Icons.multiple_stop_rounded,
      (box) => box.goToOtherSide(),
      when: isComparing,
      key: photosOtherSideKey,
    ),
    command(
      PhotosCommandIds.lineUp,
      'Line up two photos',
      Icons.join_inner_rounded,
      (box) => box.toggleLineUp(),
      when: (box) => box.canCompare,
      checked: (box) => box.input.lineUp != null,
      key: photosLineUpKey,
    ),
    command(
      PhotosCommandIds.resetLineUp,
      'Reset line-up',
      Icons.layers_clear_outlined,
      (box) => box.resetLineUp(),
      when: (box) => box.photo?.align != null,
    ),
    command(
      PhotosCommandIds.color,
      'Color of the marks',
      Icons.palette_outlined,
      (_) {},
      when: hasPhoto,
      menu: [for (final color in MarkColor.values) PhotosCommandIds.colorOf(color)],
      iconBuilder: (_, _) => MarkColorSwatch(target()?.color ?? MarkColor.red),
    ),
    for (final color in MarkColor.values)
      command(
        PhotosCommandIds.colorOf(color),
        '${color.label} marks',
        Icons.circle,
        (box) => box.setColor(color),
        when: hasPhoto,
        checked: (box) => box.color == color,
        iconBuilder: (_, _) => MarkColorSwatch(color),
      ),
    command(
      PhotosCommandIds.addPhotos,
      'Add photos',
      Icons.add_photo_alternate_outlined,
      (box) => box.addPhotos(),
      when: (box) => box.canAdd,
    ),
    command(
      PhotosCommandIds.previousPhoto,
      'Earlier photo',
      Icons.navigate_before_rounded,
      (box) => box.stepPhoto(-1),
      when: (box) => box.sight.stepped(-1, box.data) != null,
      key: LogicalKeyboardKey.pageUp,
    ),
    command(
      PhotosCommandIds.nextPhoto,
      'Later photo',
      Icons.navigate_next_rounded,
      (box) => box.stepPhoto(1),
      when: (box) => box.sight.stepped(1, box.data) != null,
      key: LogicalKeyboardKey.pageDown,
    ),
    command(
      PhotosCommandIds.deletePhoto,
      'Delete photo',
      Icons.image_not_supported_outlined,
      (box) => box.deletePhoto(),
      when: hasPhoto,
    ),
    command(
      PhotosCommandIds.unit,
      'Unit of the lengths',
      Icons.square_foot_rounded,
      (_) {},
      menu: [for (final unit in PhotosUnit.values) PhotosCommandIds.unitOf(unit), PhotosCommandIds.clearScale],
    ),
    for (final unit in PhotosUnit.values)
      command(
        PhotosCommandIds.unitOf(unit),
        unitLabel(unit),
        Icons.square_foot_rounded,
        (box) => box.setUnit(unit),
        checked: (box) => box.data.unit == unit,
      ),
    command(
      PhotosCommandIds.clearScale,
      'Remove the scale',
      Icons.square_foot_rounded,
      (box) => box.clearScale(),
      when: (box) => box.photo?.scale != null,
    ),
    // Enter on the photo. It is no shortcut here: it belongs to the button that
    // has the focus.
    command(
      PhotosCommandIds.editLabel,
      'Edit label',
      Icons.edit_outlined,
      (box) => box.editSelection(),
      when: (box) => box.selectedMark != null,
    ),
    command(
      PhotosCommandIds.follow,
      'Follow this mark',
      Icons.timeline_rounded,
      (box) => box.askFollow(),
      when: (box) => box.measuredMark != null && box.data.trackOf(box.measuredMark!) == null,
    ),
    command(
      PhotosCommandIds.unfollow,
      'Stop following',
      Icons.link_off_rounded,
      (box) => box.follow(null),
      when: (box) => box.measuredMark?.trackId != null,
    ),
    command(
      PhotosCommandIds.delete,
      'Delete marks',
      Icons.delete_outline_rounded,
      (box) => box.deleteSelection(),
      when: (box) => box.selection.isNotEmpty,
      key: LogicalKeyboardKey.delete,
      more: const [SingleActivator(LogicalKeyboardKey.backspace)],
    ),
    command(
      PhotosCommandIds.selectAll,
      'Select all marks',
      Icons.select_all_rounded,
      (box) => box.selectAll(),
      when: (box) => box.mode.takesMarks && box.marks.isNotEmpty,
      key: LogicalKeyboardKey.keyA,
      hasControl: true,
    ),
    command(
      PhotosCommandIds.selectSeveral,
      'Select several',
      Icons.library_add_check_outlined,
      (box) => box.adds = !box.adds,
      when: hasPhoto,
      checked: (box) => box.adds,
    ),
    command(
      PhotosCommandIds.details,
      'Details',
      Icons.tune_rounded,
      (box) => box.showsDetails = !box.showsDetails,
      checked: (box) => box.showsDetails,
    ),
    command(
      PhotosCommandIds.zoomOut,
      'Zoom out on the photo',
      Icons.remove_rounded,
      (box) => box.zoomBy(1 / ActivePhotos.zoomStep),
      when: hasPhoto,
    ),
    command(
      PhotosCommandIds.zoomIn,
      'Zoom in on the photo',
      Icons.add_rounded,
      (box) => box.zoomBy(ActivePhotos.zoomStep),
      when: hasPhoto,
    ),
    command(PhotosCommandIds.fit, 'Show the whole photo', Icons.fit_screen_rounded, (box) => box.fit(), when: hasPhoto),
  ];
}

String unitLabel(PhotosUnit unit) => switch (unit) {
  PhotosUnit.mm => 'Millimeters',
  PhotosUnit.cm => 'Centimeters',
  PhotosUnit.m => 'Meters',
  PhotosUnit.inch => 'Inches',
  PhotosUnit.ft => 'Feet',
};

/// A color of the marks, as they have it: with its edge.
class MarkColorSwatch extends StatelessWidget {
  const MarkColorSwatch(this.color, {super.key});

  final MarkColor color;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context);
    return SizedBox.square(
      dimension: metrics.icon,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: color.fill,
          shape: BoxShape.circle,
          border: Border.all(color: NotedColors.of(context).outlineControl),
        ),
      ),
    );
  }
}

/// Adds an empty Photo comparison box in the middle of the view, or else below
/// the selected box or the page's content, and selects it.
void insertPhotosBox(CanvasController canvas, Offset? center, BoxCodec<PhotosData> codec) {
  if (canvas.readOnly) return;
  const size = newPhotosBoxSize, gap = 16.0;
  var x = 40.0, y = 40.0;
  if (center != null) {
    x = center.dx - size.width / 2;
    y = center.dy - size.height / 2;
  } else {
    final selected = canvas.selectedId == null ? null : canvas.page.node(canvas.selectedId!)?.bounds;
    final all = canvas.page.nodes.map((node) => node.bounds).nonNulls.toList();
    final beside = selected ?? (all.isEmpty ? null : all.reduce((a, b) => a.union(b)));
    if (beside != null) {
      x = beside.x;
      y = beside.bottom + gap;
    }
  }
  final box = createBox(codec, Bounds(x, y, size.width, size.height), device: canvas.deviceName);
  canvas.insertBox(box, autofocus: true);
}
