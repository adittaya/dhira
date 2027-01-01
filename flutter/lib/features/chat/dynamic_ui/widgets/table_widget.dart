import 'dart:convert';

import 'package:flutter/material.dart';

import '../../../../theme/app_theme.dart';
import '../dynamic_component.dart';

/// Contract §2.6 `table`: structured rows with horizontal scroll on narrow
/// widths and an optional caption.
class DynamicTable extends StatelessWidget {
  const DynamicTable({required this.spec, super.key});

  final DynamicComponentSpec spec;

  List<Map<String, dynamic>> get _columns => spec.data['columns'] is List
      ? (spec.data['columns'] as List)
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList()
      : const <Map<String, dynamic>>[];

  List<Map<String, dynamic>> get _rows => spec.data['rows'] is List
      ? (spec.data['rows'] as List)
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList()
      : const <Map<String, dynamic>>[];

  static String _cell(dynamic value) {
    if (value == null) return '—';
    if (value is Map || value is List) return jsonEncode(value);
    return value.toString();
  }

  @override
  Widget build(BuildContext context) {
    final columns = _columns;
    final rows = _rows;
    final title = spec.data['title']?.toString();
    final caption = spec.data['caption']?.toString();
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppTheme.spacing),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (title != null && title.isNotEmpty) ...[
              Text(title, style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 10),
            ],
            if (columns.isEmpty)
              Text('No columns provided.', style: TextStyle(fontSize: 12, color: muted))
            else
              Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.border),
                ),
                clipBehavior: Clip.antiAlias,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Table(
                    border: TableBorder.symmetric(
                      inside: const BorderSide(color: AppColors.border, width: 0.5),
                    ),
                    columnWidths: <int, TableColumnWidth>{
                      for (var i = 0; i < columns.length; i++)
                        i: const IntrinsicColumnWidth(),
                    },
                    children: [
                      TableRow(
                        decoration: BoxDecoration(color: AppColors.elevated.withOpacity(0.6)),
                        children: columns
                            .map((column) => Padding(
                                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                                  child: Text(
                                    (column['label'] ?? column['key'] ?? '').toString(),
                                    style: const TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: 0.4,
                                    ),
                                  ),
                                ))
                            .toList(),
                      ),
                      if (rows.isEmpty)
                        TableRow(
                          children: List.generate(
                            columns.length,
                            (index) => Padding(
                              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                              child: Text(
                                index == 0 ? 'No rows' : '',
                                style: TextStyle(fontSize: 12, color: muted),
                              ),
                            ),
                          ),
                        )
                      else
                        ...rows.map((row) => TableRow(
                              children: columns
                                  .map((column) => Padding(
                                        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                                        child: Text(
                                          _cell(row[column['key']?.toString() ?? '']),
                                          style: const TextStyle(fontSize: 12, height: 1.4),
                                        ),
                                      ))
                                  .toList(),
                            )),
                    ],
                  ),
                ),
              ),
            if (caption != null && caption.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                caption,
                style: TextStyle(fontSize: 11, height: 1.4, color: muted),
              ),
            ],
          ],
        ),
      ),
    );
  }
}