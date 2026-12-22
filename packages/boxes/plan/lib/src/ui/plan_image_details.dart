// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';

import 'active_plan.dart';
import 'plan_detail_controls.dart';
import 'plan_image_loader.dart';
import 'plan_machine.dart' show PlanTool;
import 'plan_numbers.dart';
import 'plan_summary.dart';

/// The tracing image in the details panel. What it does, [plan] does.
class PlanImageDetails extends StatelessWidget {
  const PlanImageDetails({super.key, required this.plan, required this.onLeave});

  final ActivePlan plan;

  /// Gives the keyboard to the drawing.
  final VoidCallback onLeave;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    // Its picture comes, or fails, without a change of the plan.
    listenable: Listenable.merge([plan.picture]),
    builder: (context, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [const PlanDetailHeading('Tracing image'), ..._content()],
    ),
  );

  List<Widget> _content() {
    final data = plan.data, image = data.image;
    final canAdd = plan.canAddImage && !plan.isAddingImage;
    const noFiles = PlanDetailText('This page keeps no files, so no image can be added.');
    if (!data.hasImage) {
      return [
        if (!plan.canAddImage) noFiles,
        PlanDetailButton(text: 'Add image', onPressed: canAdd ? plan.addImage : null),
      ];
    }
    final state = plan.picture?.state;
    return [
      for (final problem in data.analysis.problems)
        if (problem.kind.isOfImage) PlanDetailText(problemText(problem.kind), isProblem: true),
      if (state?.text case final text?) PlanDetailText(text, isProblem: state != PlanImageState.missing),
      if (image != null) ...[
        PlanDetailSwitch(
          label: 'Show',
          value: image.isVisible,
          onChanged: (value) => plan.setImage(visible: value),
        ),
        PlanDetailSwitch(
          label: 'Lock',
          value: image.isLocked,
          onChanged: (value) => plan.setImage(locked: value),
        ),
        for (final (number, label) in const [
          (PlanImageNumber.x, 'Top left X'),
          (PlanImageNumber.y, 'Top left Y'),
          (PlanImageNumber.angle, 'Angle'),
        ])
          image.isLocked ? PlanDetailValue(label, plan.textOf(ImageNumber(number))) : _field(number, label),
        _field(PlanImageNumber.opacity, 'Opacity'),
        PlanDetailButton(text: 'Move image', onPressed: () => plan.setTool(PlanTool.moveImage)),
        PlanDetailButton(text: 'Scale image', onPressed: () => plan.askScale(ofImage: true)),
        if (!plan.canAddImage) noFiles,
        PlanDetailButton(text: 'Replace', onPressed: canAdd ? plan.replaceImage : null),
      ],
      PlanDetailButton(text: 'Remove', onPressed: plan.removeImage),
    ];
  }

  Widget _field(PlanImageNumber number, String label) => PlanDetailField(
    plan: plan,
    name: 'image-${number.name}',
    label: label,
    target: ImageNumber(number),
    onLeave: onLeave,
  );
}
