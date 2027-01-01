// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../model_model.dart';
import 'model_control.dart';
import 'model_controls.dart';
import 'model_export.dart';
import 'model_link_section.dart';
import 'model_measure_painter.dart';
import 'model_title_field.dart';
import 'model_unit_dialog.dart';
import 'model_words_ui.dart';

const Key modelPanelKey = ValueKey('model-panel');

/// The panel beside or under a model in Focus view: what it is, how big, its
/// parts, and what the page shows of it.
class ModelPanel extends StatelessWidget {
  const ModelPanel({
    super.key,
    required this.control,
    required this.isBelow,
    required this.onClose,
    required this.onLeave,
  });

  final ModelControl control;
  final bool isBelow;
  final VoidCallback onClose;

  /// Gives the keyboard back to the drawing.
  final VoidCallback onLeave;

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.delete || key == LogicalKeyboardKey.backspace) {
      final at = FocusManager.instance.primaryFocus?.context;
      if (at?.widget is EditableText || at?.findAncestorWidgetOfExactType<EditableText>() != null) {
        return KeyEventResult.ignored;
      }
      // The canvas would delete the box.
      return KeyEventResult.handled;
    }
    if (key != LogicalKeyboardKey.escape) return KeyEventResult.ignored;
    if (event is KeyDownEvent) onLeave();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme, metrics = NotedMetrics.of(context);
    final text = NotedTypography.of(context);
    final data = control.data;
    final muted = text.small.copyWith(color: colors.onSurfaceVariant);
    Widget heading(String words) => Padding(
      padding: EdgeInsets.only(top: metrics.space3, bottom: metrics.space1),
      child: Semantics(header: true, child: Text(words, style: text.label)),
    );
    final description = control.loader.description;
    final parts = [
      if (description != null)
        for (final part in description.parts) (key: part.key, name: part.name, triangles: part.triangles)
      else
        ...data.summary.parts,
    ];
    final count = description?.parts.length ?? data.summary.partCount;
    final triangles = description?.triangles ?? data.summary.triangles;
    final notes = [
      for (final note in description?.notes ?? data.summary.notes) ?modelNoteWords(note),
      if ((description?.skipped ?? data.summary.skipped) case final skipped when skipped > 0)
        '${modelCount(skipped, 'triangle', 'triangles')} without an area left out.',
    ];
    final canLook = control.canEdit && control.hasModel;
    final head = <Widget>[
      ModelTitleField(control: control, onLeave: onLeave),
      if (control.loader.detail case final detail?) Text(detail, style: muted),
      if (data.file != null) ...[
        heading('Size'),
        ..._sizes(data, text.body, muted),
        heading('Shown in'),
        _choice<ModelUnits>(
          context,
          values: ModelUnits.values,
          selected: data.units,
          label: (units) => units.code,
          onSelected: control.canEdit ? control.setUnits : null,
        ),
        if (data.format == ModelFormat.stl) ...[
          heading('The file is in'),
          DropdownButton<ModelFileUnit>(
            value: data.fileUnit,
            isExpanded: true,
            onTap: control.openFileUnit,
            onChanged: control.canEdit ? (unit) => control.setFileUnit(unit!, was: control.fileUnitWas) : null,
            items: [
              for (final unit in ModelFileUnit.values) DropdownMenuItem(value: unit, child: Text(modelUnitName(unit))),
            ],
          ),
        ],
        heading('On the page'),
        ListenableBuilder(
          listenable: control.viewport,
          builder: (context, _) {
            final isKept = control.viewport.isKept(data, isTooDense: control.isTooDense(data));
            return Wrap(
              spacing: metrics.space1,
              runSpacing: metrics.space1,
              children: [
                ModelTextButton(
                  label: isKept ? ModelText.kept : ModelText.keepView,
                  isOutlined: true,
                  onPressed: canLook && !isKept ? control.keepView : null,
                ),
                ModelTextButton(
                  label: 'Fit on the page',
                  isOutlined: true,
                  onPressed: canLook && data.view != null ? control.fitOnPage : null,
                ),
              ],
            );
          },
        ),
      ],
      heading('Background'),
      _choice<ModelBackground?>(
        context,
        values: const [null, ...ModelBackground.values],
        selected: data.background,
        label: (background) => switch (background) {
          null => 'Theme',
          ModelBackground.light => 'Light',
          ModelBackground.dark => 'Dark',
        },
        onSelected: control.canEdit ? control.setBackground : null,
      ),
      if (data.shownMeasurements.isNotEmpty) ...[
        heading('Measurements'),
        for (final (index, measurement) in data.shownMeasurements.indexed)
          Row(
            children: [
              Expanded(child: Text(modelLength(data, measurement.a, measurement.b), style: text.body)),
              ModelIconButton(
                label: 'Remove measurement ${index + 1}',
                icon: Icons.delete_outline_rounded,
                onPressed: control.canEdit ? () => control.removeMeasurement(measurement.id) : null,
              ),
            ],
          ),
      ],
      if (data.problems.isNotEmpty) ...[
        heading('Needs repair'),
        for (final problem in data.problems)
          Row(
            children: [
              Expanded(child: Text(_problem(problem), style: text.small)),
              ModelTextButton(
                label: 'Delete',
                onPressed: control.canEdit ? () => control.removeProblem(problem) : null,
              ),
            ],
          ),
      ],
      if (!data.isWritable && !data.hasUnwritableField)
        ModelTextButton(label: 'Remove what can\'t be saved', onPressed: control.removeUnwritable),
      ModelLinkSection(control: control),
      if (data.file != null) ...[
        heading(count == 1 ? '1 part' : '${grouped(count)} parts'),
        // Always there: nothing under it moves when a part is hidden.
        Align(
          alignment: Alignment.centerLeft,
          child: ModelTextButton(
            label: 'Show all',
            onPressed: canLook && data.hidden.isNotEmpty ? control.showAll : null,
          ),
        ),
      ],
    ];
    final tail = <Widget>[
      if (data.file != null && count > parts.length) Text('and ${grouped(count - parts.length)} more', style: muted),
      if (data.file != null) ...[
        heading(modelCount(triangles, 'triangle', 'triangles')),
        for (final note in notes) Text(note, style: muted),
        ListenableBuilder(
          listenable: control.module.exports,
          builder: (context, _) {
            final exports = control.module.exports;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                heading('Image export'),
                _choice<int>(
                  context,
                  values: modelExportSides,
                  selected: exports.side,
                  label: (side) => '${grouped(side)} px',
                  onSelected: exports.setSide,
                ),
                _choice<bool>(
                  context,
                  values: const [false, true],
                  selected: exports.isTransparent,
                  label: (value) => value ? 'Transparent' : 'With background',
                  onSelected: exports.setTransparent,
                ),
                // The host's own command: a box can't start it. Devices have
                // none yet.
                if (kIsWeb || !const {TargetPlatform.android, TargetPlatform.iOS}.contains(defaultTargetPlatform))
                  Text('To export, choose File, then Export.', style: muted),
              ],
            );
          },
        ),
      ],
    ];
    Widget part(({String key, String name, int triangles}) part, int index) {
      final shown = !data.hidden.contains(part.key);
      final name = shownName(part.name).isEmpty ? 'Part ${index + 1}' : shownName(part.name);
      return Row(
        children: [
          Expanded(
            child: Tooltip(
              message: name,
              excludeFromSemantics: true,
              child: Text(name, style: text.body, maxLines: 2, overflow: TextOverflow.ellipsis),
            ),
          ),
          ModelIconButton(
            label: shown ? 'Hide $name' : 'Show $name',
            icon: shown ? Icons.visibility_outlined : Icons.visibility_off_outlined,
            onPressed: canLook ? () => control.setHidden([part.key], hidden: shown) : null,
          ),
          ModelIconButton(
            label: 'Show only $name',
            icon: Icons.filter_center_focus_rounded,
            onPressed: canLook && count > 1 ? () => control.onlyThis(part.key) : null,
          ),
        ],
      );
    }

    final listed = data.file == null ? 0 : parts.length;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onKey,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surface,
          border: isBelow
              ? Border(top: BorderSide(color: colors.outlineVariant))
              : Border(left: BorderSide(color: colors.outlineVariant)),
        ),
        child: Material(
          key: modelPanelKey,
          type: MaterialType.transparency,
          child: ListView.builder(
            primary: false,
            padding: EdgeInsets.all(metrics.space3),
            itemCount: head.length + listed + tail.length,
            itemBuilder: (context, i) => i < head.length
                ? (i == 0
                      ? Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(child: head.first),
                            ModelIconButton(label: 'Close the panel', icon: Icons.close_rounded, onPressed: onClose),
                          ],
                        )
                      : head[i])
                : i < head.length + listed
                ? part(parts[i - head.length], i - head.length)
                : tail[i - head.length - listed],
          ),
        ),
      ),
    );
  }

  /// Width, depth and height, and those of what is shown when parts are hidden.
  List<Widget> _sizes(ModelData data, TextStyle style, TextStyle muted) {
    final unit = data.fileUnit, description = control.loader.description;
    final size = description == null
        ? data.summary.size
        : (x: description.bounds.width, y: description.bounds.depth, z: description.bounds.height);
    if (unit == null || size == null) return [Text('Not known', style: muted)];
    final shown = data.hidden.isEmpty || description == null ? null : description.boundsWithout(data.hidden);
    final hidesAll = data.hidden.isNotEmpty && description != null && shown == null;
    return [
      for (final (name, value) in [('Width', size.x), ('Depth', size.y), ('Height', size.z)])
        Text('$name ${data.units.length(value, unit)}', style: style),
      // Its room is kept when nothing is hidden.
      Visibility(
        visible: shown != null || hidesAll,
        maintainSize: true,
        maintainAnimation: true,
        maintainState: true,
        child: Text(
          hidesAll
              ? 'Shown: nothing'
              : 'Shown: ${data.units.size(switch (shown ?? description?.bounds) {
                  final box? => (x: box.width, y: box.depth, z: box.height),
                  null => size,
                }, unit)}',
          style: muted,
        ),
      ),
    ];
  }

  static String _problem(ModelProblem problem) => switch (problem.reason) {
    ModelUnusableReason.hiddenNotAList => 'The list of hidden parts',
    ModelUnusableReason.notAList => 'The measurements',
    _ => 'Measurement ${problem.index! + 1}',
  };

  Widget _choice<T>(
    BuildContext context, {
    required List<T> values,
    required T selected,
    required String Function(T value) label,
    required void Function(T value)? onSelected,
  }) {
    final metrics = NotedMetrics.of(context), colors = Theme.of(context).colorScheme;
    return Wrap(
      spacing: metrics.space1,
      runSpacing: metrics.space1,
      children: [
        for (final value in values)
          ChoiceChip(
            label: Text(label(value)),
            selected: value == selected,
            showCheckmark: false,
            selectedColor: colors.secondaryContainer,
            side: WidgetStateBorderSide.resolveWith(
              (states) => states.contains(WidgetState.focused) ? BorderSide(color: colors.primary, width: 2) : null,
            ),
            onSelected: onSelected == null ? null : (_) => onSelected(value),
          ),
      ],
    );
  }
}
