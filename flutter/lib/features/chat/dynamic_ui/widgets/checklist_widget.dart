import 'package:flutter/material.dart';

import '../../../../widgets/structured_content.dart';
import '../dynamic_component.dart';

/// Contract `checklist`: interactive checklist with live progress percentage.
class DynamicChecklist extends StatelessWidget {
  const DynamicChecklist({required this.spec, super.key});

  final DynamicComponentSpec spec;

  @override
  Widget build(BuildContext context) => StructuredChecklist(data: spec.data);
}
