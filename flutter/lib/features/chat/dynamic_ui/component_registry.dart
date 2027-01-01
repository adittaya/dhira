import 'package:flutter/widgets.dart';

import 'dynamic_component.dart';
import 'widgets/activity_widget.dart';
import 'widgets/calculator_widget.dart';
import 'widgets/card_widget.dart';
import 'widgets/checklist_widget.dart';
import 'widgets/chart_widget.dart';
import 'widgets/confirmation_widget.dart';
import 'widgets/error_widget.dart';
import 'widgets/file_input_widget.dart';
import 'widgets/form_widget.dart';
import 'widgets/plan_widget.dart';
import 'widgets/preview_widget.dart';
import 'widgets/summary_widget.dart';
import 'widgets/table_widget.dart';
import 'widgets/workflow_widget.dart';

typedef DynamicWidgetBuilder = Widget Function(BuildContext context, DynamicComponentSpec spec);

/// One entry per protocol-contract component type. Supporting a new type =
/// adding a widget file + one entry here; nothing else changes.
final Map<String, DynamicWidgetBuilder> dynamicComponentRegistry = <String, DynamicWidgetBuilder>{
  'form': (context, spec) => DynamicForm(spec: spec),
  'card': (context, spec) => DynamicCard(spec: spec),
  'confirmation': (context, spec) => DynamicConfirmation(spec: spec),
  'plan': (context, spec) => DynamicPlan(spec: spec),
  'activity': (context, spec) => DynamicActivity(spec: spec),
  'table': (context, spec) => DynamicTable(spec: spec),
  'chart': (context, spec) => DynamicChart(spec: spec),
  'preview': (context, spec) => DynamicPreview(spec: spec),
  'file_input': (context, spec) => DynamicFileInput(spec: spec),
  'error': (context, spec) => DynamicError(spec: spec),
  'summary': (context, spec) => DynamicSummary(spec: spec),
  'workflow': (context, spec) => DynamicWorkflow(spec: spec),
  'calculator': (context, spec) => DynamicCalculator(spec: spec),
  'checklist': (context, spec) => DynamicChecklist(spec: spec),
};