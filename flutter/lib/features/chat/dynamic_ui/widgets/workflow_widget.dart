import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../theme/app_theme.dart';
import '../../../../widgets/common.dart';
import '../dynamic_component.dart';

/// Contract §2.12 `workflow`: nodes + edges as a meaningful layered diagram.
/// Nodes are layered top-to-bottom (longest-path from the roots), edges are
/// drawn as curved connectors with arrowheads; status drives node colors.
class DynamicWorkflow extends StatelessWidget {
  const DynamicWorkflow({required this.spec, super.key});

  final DynamicComponentSpec spec;

  List<_WfNode> get _nodes => spec.data['nodes'] is List
      ? (spec.data['nodes'] as List)
          .whereType<Map>()
          .map((row) {
            final map = Map<String, dynamic>.from(row);
            return _WfNode(
              id: (map['id'] ?? '').toString(),
              label: (map['label'] ?? '').toString(),
              status: (map['status'] ?? '').toString(),
            );
          })
          .where((node) => node.id.isNotEmpty)
          .toList()
      : const <_WfNode>[];

  List<_WfEdge> get _edges => spec.data['edges'] is List
      ? (spec.data['edges'] as List)
          .whereType<Map>()
          .map((row) {
            final map = Map<String, dynamic>.from(row);
            return _WfEdge(
              from: (map['from'] ?? '').toString(),
              to: (map['to'] ?? '').toString(),
            );
          })
          .where((edge) => edge.from.isNotEmpty && edge.to.isNotEmpty)
          .toList()
      : const <_WfEdge>[];

  @override
  Widget build(BuildContext context) {
    final title = spec.data['title']?.toString();
    final nodes = _nodes;
    final edges = _edges;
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
            if (nodes.isEmpty)
              Text('No workflow nodes provided.', style: TextStyle(fontSize: 12, color: muted))
            else
              LayoutBuilder(
                builder: (context, constraints) {
                  final layout = _layout(
                    nodes: nodes,
                    edges: edges,
                    width: math.max(constraints.maxWidth, 220),
                  );
                  final nodeColors = <Color>[
                    for (final node in nodes)
                      switch (toneFromName(node.status)) {
                        StatusTone.neutral => AppColors.border,
                        _ => toneColor(toneFromName(node.status)),
                      },
                  ];
                  return SizedBox(
                    width: constraints.maxWidth,
                    height: layout.height,
                    child: CustomPaint(
                      painter: _WorkflowPainter(
                        positions: layout.positions,
                        boxWidths: layout.boxWidths,
                        layersOfNode: layout.layersOfNode,
                        indexById: <String, int>{
                          for (var i = 0; i < nodes.length; i++) nodes[i].id: i,
                        },
                        edges: edges,
                        nodeColors: nodeColors,
                        labels: <String>[for (final node in nodes) node.label],
                        textColor: Theme.of(context).colorScheme.onSurface,
                      ),
                    ),
                  );
                },
              ),
          ],
        ),
      ),
    );
  }

  static _WorkflowLayout _layout({
    required List<_WfNode> nodes,
    required List<_WfEdge> edges,
    required double width,
  }) {
    final indexById = <String, int>{
      for (var i = 0; i < nodes.length; i++) nodes[i].id: i,
    };
    final outgoing = <int, List<int>>{
      for (var i = 0; i < nodes.length; i++) i: <int>[],
    };
    final inDegree = List<int>.filled(nodes.length, 0);
    for (final edge in edges) {
      final from = indexById[edge.from];
      final to = indexById[edge.to];
      if (from == null || to == null || from == to) continue;
      outgoing[from]!.add(to);
      inDegree[to] = inDegree[to] + 1;
    }

    final layerOf = List<int>.filled(nodes.length, -1);
    final queue = <int>[];
    final enqueued = <int>{};
    for (var i = 0; i < nodes.length; i++) {
      if (inDegree[i] == 0) {
        layerOf[i] = 0;
        queue.add(i);
        enqueued.add(i);
      }
    }
    if (queue.isEmpty && nodes.isNotEmpty) {
      layerOf[0] = 0;
      queue.add(0);
      enqueued.add(0);
    }
    var head = 0;
    while (head < queue.length) {
      final current = queue[head];
      head++;
      for (final next in outgoing[current]!) {
        final candidate = layerOf[current] + 1;
        if (candidate > layerOf[next]) layerOf[next] = candidate;
        if (!enqueued.contains(next)) {
          enqueued.add(next);
          queue.add(next);
        }
      }
    }
    var maxLayer = 0;
    for (final value in layerOf) {
      if (value > maxLayer) maxLayer = value;
    }
    for (var i = 0; i < nodes.length; i++) {
      if (layerOf[i] == -1) {
        maxLayer++;
        layerOf[i] = maxLayer;
      }
    }

    final layers = <List<int>>[];
    for (final value in layerOf) {
      while (layers.length <= value) {
        layers.add(<int>[]);
      }
    }
    for (var i = 0; i < nodes.length; i++) {
      layers[layerOf[i]].add(i);
    }

    const boxHeight = 40.0;
    const vGap = 38.0;
    const gap = 14.0;
    final positions = List<Offset>.filled(nodes.length, Offset.zero);
    final boxWidths = List<double>.filled(nodes.length, 120);
    for (var l = 0; l < layers.length; l++) {
      final layer = layers[l];
      final count = layer.length;
      final available = width - 24;
      final boxWidth =
          math.min(150.0, math.max(64.0, (available - gap * (count - 1)) / count));
      final rowWidth = boxWidth * count + gap * (count - 1);
      final startX = (width - rowWidth) / 2;
      final y = 8 + l * (boxHeight + vGap);
      for (var i = 0; i < count; i++) {
        positions[layer[i]] = Offset(startX + i * (boxWidth + gap), y);
        boxWidths[layer[i]] = boxWidth;
      }
    }

    return _WorkflowLayout(
      positions: positions,
      boxWidths: boxWidths,
      layersOfNode: layerOf,
      height: 16 + math.max(layers.length, 1) * (boxHeight + vGap) - vGap,
    );
  }
}

class _WorkflowLayout {
  const _WorkflowLayout({
    required this.positions,
    required this.boxWidths,
    required this.layersOfNode,
    required this.height,
  });

  final List<Offset> positions;
  final List<double> boxWidths;
  final List<int> layersOfNode;
  final double height;
}

class _WfNode {
  const _WfNode({required this.id, required this.label, required this.status});

  final String id;
  final String label;
  final String status;
}

class _WfEdge {
  const _WfEdge({required this.from, required this.to});

  final String from;
  final String to;
}

class _WorkflowPainter extends CustomPainter {
  _WorkflowPainter({
    required this.positions,
    required this.boxWidths,
    required this.layersOfNode,
    required this.indexById,
    required this.edges,
    required this.nodeColors,
    required this.labels,
    required this.textColor,
  });

  final List<Offset> positions;
  final List<double> boxWidths;
  final List<int> layersOfNode;
  final Map<String, int> indexById;
  final List<_WfEdge> edges;
  final List<Color> nodeColors;
  final List<String> labels;
  final Color textColor;

  static const double _boxHeight = 40;
  static const double _vGap = 38;

  @override
  void paint(Canvas canvas, Size size) {
    // Edges first (under the nodes).
    final edgePaint = Paint()
      ..color = AppColors.quiet
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.3;
    final edgeFill = Paint()..color = AppColors.quiet;
    for (final edge in edges) {
      final from = indexById[edge.from];
      final to = indexById[edge.to];
      if (from == null || to == null || from == to) continue;
      final start = Offset(positions[from].dx + boxWidths[from] / 2, positions[from].dy + _boxHeight);
      final end = Offset(positions[to].dx + boxWidths[to] / 2, positions[to].dy);
      final forward = layersOfNode[to] > layersOfNode[from];
      final Offset c1;
      final Offset c2;
      if (forward) {
        c1 = Offset(start.dx, start.dy + _vGap * 0.55);
        c2 = Offset(end.dx, end.dy - _vGap * 0.55);
      } else {
        c1 = Offset(start.dx + 44, start.dy + 12);
        c2 = Offset(end.dx + 44, end.dy - 12);
      }
      final path = Path()
        ..moveTo(start.dx, start.dy)
        ..cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, end.dx, end.dy);
      canvas.drawPath(path, edgePaint);

      // Arrowhead at the target, aligned with the incoming tangent.
      final tangent = end - c2;
      final length = tangent.distance == 0 ? 1.0 : tangent.distance;
      final dir = Offset(tangent.dx / length, tangent.dy / length);
      final perp = Offset(-dir.dy, dir.dx);
      final arrow = Path()
        ..moveTo(end.dx, end.dy)
        ..lineTo(end.dx - dir.dx * 8 + perp.dx * 4.5, end.dy - dir.dy * 8 + perp.dy * 4.5)
        ..lineTo(end.dx - dir.dx * 8 - perp.dx * 4.5, end.dy - dir.dy * 8 - perp.dy * 4.5)
        ..close();
      canvas.drawPath(arrow, edgeFill);
    }

    // Nodes.
    for (var i = 0; i < positions.length; i++) {
      final color = i < nodeColors.length ? nodeColors[i] : AppColors.border;
      final rect = Rect.fromLTWH(positions[i].dx, positions[i].dy, boxWidths[i], _boxHeight);
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(10)),
        Paint()..color = color.withOpacity(0.10),
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(10)),
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2,
      );
      final painter = TextPainter(
        text: TextSpan(
          text: i < labels.length ? labels[i] : '',
          style: TextStyle(
            color: textColor,
            fontSize: 11,
            fontWeight: FontWeight.w600,
            height: 1.2,
          ),
        ),
        textDirection: TextDirection.ltr,
        textAlign: TextAlign.center,
        maxLines: 2,
        ellipsis: '…',
      )..layout(maxWidth: boxWidths[i] - 14);
      painter.paint(
        canvas,
        Offset(
          rect.left + (rect.width - painter.width) / 2,
          rect.top + (rect.height - painter.height) / 2,
        ),
      );
    }
  }

  @override
  bool shouldRepaint(_WorkflowPainter oldDelegate) =>
      oldDelegate.positions != positions ||
      oldDelegate.edges != edges ||
      oldDelegate.nodeColors != nodeColors ||
      oldDelegate.textColor != textColor;
}