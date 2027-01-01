import 'package:flutter/material.dart';

import '../../../../widgets/structured_content.dart';
import '../dynamic_component.dart';

/// Contract `calculator`: interactive sliders with live computed outputs.
class DynamicCalculator extends StatelessWidget {
  const DynamicCalculator({required this.spec, super.key});

  final DynamicComponentSpec spec;

  @override
  Widget build(BuildContext context) => StructuredCalculator(data: spec.data);
}
