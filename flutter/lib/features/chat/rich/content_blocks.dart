import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:http/http.dart' as http;
import 'package:highlight/highlight.dart' as hl;

import 'package:url_launcher/url_launcher.dart';

import '../../../theme/app_theme.dart';
import '../../../widgets/common.dart';
import '../../../widgets/structured_content.dart';

/// Native rich content-block renderer.
///
/// The AI calls the `respond_blocks` tool with a typed block list; the backend
/// validates and persists them; this renderer dispatches each block to a
/// dedicated native widget.

// ---------------------------------------------------------------------------
// Protocol types
// ---------------------------------------------------------------------------

class ContentBlock {
  ContentBlock({required this.type, required this.data});

  factory ContentBlock.fromJson(Map<String, dynamic> json) => ContentBlock(
        type: (json['type'] ?? 'markdown').toString(),
        data: json['data'] is Map ? Map<String, dynamic>.from(json['data'] as Map) : <String, dynamic>{},
      );

  final String type;
  final Map<String, dynamic> data;

  String get content => (data['content'] ?? '').toString();
  String get title => (data['title'] ?? '').toString();
}

/// Parses a message's `context.blocks` list into ContentBlock objects.
List<ContentBlock> parseBlocks(Map<String, dynamic>? context) {
  if (context == null) return const [];
  final raw = context['blocks'];
  if (raw is! List) return const [];
  return raw
      .whereType<Map>()
      .map((b) => ContentBlock.fromJson(Map<String, dynamic>.from(b)))
      .toList();
}

// ---------------------------------------------------------------------------
// Central renderer
// ---------------------------------------------------------------------------

class ContentBlockList extends StatelessWidget {
  const ContentBlockList({required this.blocks, this.onUseText, super.key});

  final List<ContentBlock> blocks;
  final ValueChanged<String>? onUseText;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final block in blocks) ...[
          ContentBlockView(block: block, onUseText: onUseText),
          const SizedBox(height: 10),
        ],
      ],
    );
  }
}

class ContentBlockView extends StatelessWidget {
  const ContentBlockView({required this.block, this.onUseText, super.key});

  final ContentBlock block;
  final ValueChanged<String>? onUseText;

  @override
  Widget build(BuildContext context) {
    switch (block.type) {
      case 'markdown':
        return RichMarkdownView(content: block.content);
      case 'prompt':
        return PromptBlock(
          content: block.content,
          title: block.title.isEmpty ? 'PROMPT' : block.title.toUpperCase(),
        );
      case 'code':
        return CodeBlock(
          code: block.content,
          language: (block.data['language'] ?? '').toString(),
          title: block.title,
        );
      case 'table':
        return TableBlock(
          headers: _stringList(block.data['headers']),
          rows: _rowList(block.data['rows']),
          title: block.title,
        );
      case 'chart':
        return ChartBlock(
          chartType: (block.data['chart_type'] ?? 'bar').toString(),
          labels: _stringList(block.data['labels']),
          values: _numList(block.data['values']),
          title: block.title,
        );
      case 'diagram':
        return DiagramBlock(
          content: block.content,
          diagramType: (block.data['diagram_type'] ?? 'flowchart').toString(),
          title: block.title,
        );
      case 'media':
        return MediaBlock(
          url: (block.data['url'] ?? '').toString(),
          mediaType: (block.data['media_type'] ?? 'image').toString(),
          title: block.title,
          caption: (block.data['caption'] ?? '').toString(),
          source: (block.data['source'] ?? '').toString(),
        );
      case 'artifact':
        return ArtifactBlock(
          artifactId: (block.data['artifact_id'] ?? '').toString(),
          title: block.title,
          kind: (block.data['kind'] ?? 'file').toString(),
          format: (block.data['format'] ?? '').toString(),
          size: (block.data['size'] ?? 0) is num ? (block.data['size'] as num).toInt() : 0,
          url: (block.data['url'] ?? '').toString(),
        );
      case 'message':
        return StructuredMessageCard(data: block.data, onUseText: onUseText);
      case 'metrics':
        return StructuredMetrics(data: block.data);
      case 'progress':
        return StructuredProgress(data: block.data);
      case 'checklist':
        return StructuredChecklist(data: block.data);
      case 'calculator':
        return StructuredCalculator(data: block.data);
      case 'sources':
        return StructuredSources(data: block.data);
      case 'workflow':
        return StructuredFlow(data: block.data);
      case 'activity':
        return StructuredFlow(data: block.data, arrows: false);
      case 'error':
        return ErrorBlock(message: block.content);
      case 'plan':
        return PlanBlock(title: block.title, steps: _mapList(block.data['steps']));
      case 'summary':
        return SummaryBlock(title: block.title, items: _mapList(block.data['items']));
      default:
        return RichMarkdownView(content: block.content);
    }
  }

  static List<String> _stringList(dynamic value) =>
      value is List ? value.map((v) => v.toString()).toList() : <String>[];

  static List<List<String>> _rowList(dynamic value) =>
      value is List
          ? value.map((row) => row is List ? row.map((c) => c.toString()).toList() : [row.toString()]).toList()
          : <List<String>>[];

  static List<double> _numList(dynamic value) =>
      value is List
          ? value.map((v) => v is num ? v.toDouble() : (double.tryParse(v.toString()) ?? 0)).toList()
          : <double>[];

  static List<Map<String, dynamic>> _mapList(dynamic value) =>
      value is List ? value.whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList() : <Map<String, dynamic>>[];
}

// ---------------------------------------------------------------------------
// Rich Markdown
// ---------------------------------------------------------------------------

class RichMarkdownView extends StatelessWidget {
  const RichMarkdownView({required this.content, super.key});

  final String content;

  void _launch(String? href) {
    if (href != null) {
      launchUrl(Uri.parse(href), mode: LaunchMode.externalApplication);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return MarkdownBody(
      data: content,
      selectable: true,
      styleSheet: MarkdownStyleSheet(
        h1: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700, color: Colors.white),
        h2: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700, color: Colors.white),
        h3: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600, color: Colors.white),
        p: const TextStyle(color: Colors.white, fontSize: 14, height: 1.5),
        listBullet: const TextStyle(color: Colors.white, fontSize: 14, height: 1.5),
        blockquote: const TextStyle(color: Colors.white70, fontSize: 14, fontStyle: FontStyle.italic),
        blockquoteDecoration: BoxDecoration(
          color: Colors.white.withAlpha(13),
          border: const Border(left: BorderSide(color: AppColors.accent, width: 3)),
          borderRadius: BorderRadius.circular(4),
        ),
        tableHead: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 13),
        tableBody: const TextStyle(color: Colors.white, fontSize: 13),
        tableBorder: TableBorder.all(color: Colors.white24, borderRadius: BorderRadius.circular(6)),
        code: const TextStyle(color: Color(0xFFA5D6FF), fontSize: 13, fontFamily: 'monospace'),
        codeblockDecoration: BoxDecoration(
          color: const Color(0xFF1E1E2E),
          borderRadius: BorderRadius.circular(8),
        ),
        strong: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
        em: const TextStyle(color: Colors.white, fontStyle: FontStyle.italic),
        a: const TextStyle(color: Color(0xFF8AB4FF), decoration: TextDecoration.underline),
        horizontalRuleDecoration: const BoxDecoration(border: Border(top: BorderSide(color: Colors.white24))),
      ),
      onTapLink: (_, href, __) => _launch(href),
    );
  }
}

// ---------------------------------------------------------------------------
// Prompt / Writing Block
// ---------------------------------------------------------------------------

class PromptBlock extends StatefulWidget {
  const PromptBlock({required this.content, this.title = 'PROMPT', super.key});

  final String content;
  final String title;

  @override
  State<PromptBlock> createState() => _PromptBlockState();
}

class _PromptBlockState extends State<PromptBlock> {
  bool _copied = false;
  bool _expanded = false;
  static const _collapsedLines = 10;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.content));
    if (!mounted) return;
    setState(() => _copied = true);
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final lines = widget.content.split('\n');
    final isLong = lines.length > _collapsedLines || widget.content.length > 700;
    final display = isLong && !_expanded
        ? (lines.length > _collapsedLines ? lines.take(_collapsedLines).join('\n') : widget.content.substring(0, 700))
        : widget.content;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 4),
      decoration: BoxDecoration(
        color: const Color(0xFF0D1117),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFF30363D)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: const BoxDecoration(
              color: Color(0xFF161B22),
              borderRadius: BorderRadius.vertical(top: Radius.circular(10)),
            ),
            child: Row(
              children: [
                const Icon(Icons.auto_awesome, size: 14, color: Color(0xFF58A6FF)),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(widget.title, style: const TextStyle(
                    color: Colors.white60, fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: 1.2,
                  )),
                ),
                InkWell(
                  onTap: _copy,
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(_copied ? Icons.check_circle_outline : Icons.copy, size: 14,
                          color: _copied ? Colors.greenAccent : Colors.white60),
                      const SizedBox(width: 4),
                      Text(_copied ? 'Copied' : 'Copy',
                          style: TextStyle(fontSize: 11, color: _copied ? Colors.greenAccent : Colors.white60)),
                    ]),
                  ),
                ),
              ],
            ),
          ),
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: _expanded ? 500 : 260),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(12),
              child: SelectableText(display, style: const TextStyle(
                color: Color(0xFFC9D1D9), fontSize: 13, height: 1.55, fontFamily: 'monospace',
              )),
            ),
          ),
          if (isLong)
            InkWell(
              onTap: () => setState(() => _expanded = !_expanded),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 8),
                decoration: const BoxDecoration(
                  color: Color(0xFF161B22),
                  borderRadius: BorderRadius.vertical(bottom: Radius.circular(10)),
                ),
                child: Center(
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(_expanded ? Icons.expand_less : Icons.expand_more, size: 16, color: Colors.white54),
                    const SizedBox(width: 4),
                    Text(_expanded ? 'Collapse' : 'Show full prompt',
                        style: const TextStyle(color: Colors.white54, fontSize: 11)),
                  ]),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Code Block (syntax-highlighted)
// ---------------------------------------------------------------------------

class CodeBlock extends StatefulWidget {
  const CodeBlock({required this.code, this.language = '', this.title = '', super.key});

  final String code;
  final String language;
  final String title;

  @override
  State<CodeBlock> createState() => _CodeBlockState();
}

class _CodeBlockState extends State<CodeBlock> {
  bool _copied = false;
  bool _expanded = false;

  static const _collapsedLines = 16;

  static const _langLabels = <String, String>{
    'dart': 'Dart', 'python': 'Python', 'py': 'Python', 'javascript': 'JavaScript',
    'js': 'JavaScript', 'typescript': 'TypeScript', 'ts': 'TypeScript', 'html': 'HTML',
    'css': 'CSS', 'json': 'JSON', 'sql': 'SQL', 'bash': 'Bash', 'shell': 'Shell',
    'sh': 'Shell', 'yaml': 'YAML', 'yml': 'YAML', 'markdown': 'Markdown', 'md': 'Markdown',
    'java': 'Java', 'kotlin': 'Kotlin', 'swift': 'Swift', 'go': 'Go', 'rust': 'Rust',
    'xml': 'XML', 'toml': 'TOML',
  };

  String get _detectedLanguage {
    var lang = widget.language.trim().toLowerCase();
    if (lang.isNotEmpty) return lang;
    if (widget.code.contains('def ') && widget.code.contains(':')) return 'python';
    if (widget.code.contains('import ') && widget.code.contains('from ')) return 'python';
    if (widget.code.contains('void main()') || widget.code.contains('Widget build')) return 'dart';
    if (widget.code.startsWith('{') || widget.code.startsWith('[')) return 'json';
    if (widget.code.contains('SELECT ') || widget.code.contains('INSERT ')) return 'sql';
    if (widget.code.startsWith('#!') || widget.code.contains('echo ')) return 'bash';
    if (widget.code.contains('<!DOCTYPE') || widget.code.contains('<html')) return 'html';
    return '';
  }

  String get _displayLabel => _langLabels[_detectedLanguage] ?? _detectedLanguage.toUpperCase();

  List<TextSpan> _highlighted() {
    final lang = _detectedLanguage;
    try {
      final result = hl.highlight.parse(widget.code, language: lang.isEmpty ? null : lang);
      return _nodesToSpans(result.nodes);
    } catch (_) {
      return [TextSpan(text: widget.code)];
    }
  }

  List<TextSpan> _nodesToSpans(List<hl.Node>? nodes) {
    if (nodes == null) return [];
    return nodes.map((node) {
      if (node.children != null && node.children!.isNotEmpty) {
        // Element node — apply token colour to all children.
        final color = _tokenColor(node.className);
        return TextSpan(text: '', children: _nodesToSpans(node.children), style: TextStyle(color: color));
      }
      // Text leaf node.
      return TextSpan(text: node.value ?? '', style: TextStyle(color: _tokenColor(node.className)));
    }).toList();
  }

  static const _tokenColors = <String, Color>{
    'keyword': Color(0xFFFF7B72), 'string': Color(0xFFA5D6FF), 'number': Color(0xFF79C0FF),
    'comment': Color(0xFF8B949E), 'built_in': Color(0xFFFFA657), 'title': Color(0xFFD2A8FF),
    'function': Color(0xFFD2A8FF), 'class': Color(0xFFFFA657), 'variable': Color(0xFFFFA657),
    'literal': Color(0xFF79C0FF), 'meta': Color(0xFF8B949E), 'type': Color(0xFFFFA657),
    'operator': Color(0xFFFF7B72), 'punctuation': Color(0xFFC9D1D9), 'symbol': Color(0xFFFFA657),
    'attr': Color(0xFF79C0FF), 'attribute': Color(0xFF79C0FF), 'subst': Color(0xFFC9D1D9),
    'section': Color(0xFF79C0FF), 'name': Color(0xFFD2A8FF), 'tag': Color(0xFF7EE787),
    'selector-tag': Color(0xFF7EE787), 'template-variable': Color(0xFFFFA657),
    'addition': Color(0xFF7EE787), 'deletion': Color(0xFFFF7B72),
  };

  Color _tokenColor(String? className) => _tokenColors[className ?? ''] ?? const Color(0xFFC9D1D9);

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.code));
    if (!mounted) return;
    setState(() => _copied = true);
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final lines = widget.code.split('\n');
    final isLong = lines.length > _collapsedLines;
    final displayText = isLong && !_expanded
        ? lines.take(_collapsedLines).join('\n') + '\n\u2026 (${lines.length - _collapsedLines} more lines)'
        : widget.code;
    final spans = isLong && !_expanded
        ? _highlightedFor(displayText)
        : _highlighted();

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 4),
      decoration: BoxDecoration(
        color: const Color(0xFF0D1117),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFF30363D)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: const BoxDecoration(
              color: Color(0xFF161B22),
              borderRadius: BorderRadius.vertical(top: Radius.circular(10)),
            ),
            child: Row(
              children: [
                const Icon(Icons.code, size: 14, color: Color(0xFF58A6FF)),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(widget.title.isNotEmpty ? widget.title : _displayLabel,
                      style: const TextStyle(color: Colors.white60, fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: 0.8)),
                ),
                InkWell(
                  onTap: _copy,
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(_copied ? Icons.check_circle_outline : Icons.copy, size: 14,
                          color: _copied ? Colors.greenAccent : Colors.white60),
                      const SizedBox(width: 4),
                      Text(_copied ? 'Copied' : 'Copy',
                          style: TextStyle(fontSize: 11, color: _copied ? Colors.greenAccent : Colors.white60)),
                    ]),
                  ),
                ),
              ],
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.all(12),
            child: SelectableText.rich(
              TextSpan(children: spans.map((s) => s).toList()),
              style: const TextStyle(color: Color(0xFFC9D1D9), fontSize: 13, fontFamily: 'monospace', height: 1.5),
            ),
          ),
          if (isLong)
            InkWell(
              onTap: () => setState(() => _expanded = !_expanded),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 8),
                decoration: const BoxDecoration(
                  color: Color(0xFF161B22),
                  borderRadius: BorderRadius.vertical(bottom: Radius.circular(10)),
                ),
                child: Center(
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(_expanded ? Icons.expand_less : Icons.expand_more, size: 16, color: Colors.white54),
                    const SizedBox(width: 4),
                    Text(_expanded ? 'Collapse' : 'Show all ${lines.length} lines',
                        style: const TextStyle(color: Colors.white54, fontSize: 11)),
                  ]),
                ),
              ),
            ),
        ],
      ),
    );
  }

  List<TextSpan> _highlightedFor(String text) {
    return [TextSpan(text: text, style: const TextStyle(color: Color(0xFFC9D1D9)))];
  }
}

// ---------------------------------------------------------------------------
// Table Block
// ---------------------------------------------------------------------------

class TableBlock extends StatelessWidget {
  const TableBlock({required this.headers, required this.rows, this.title = '', super.key});

  final List<String> headers;
  final List<List<String>> rows;
  final String title;

  @override
  Widget build(BuildContext context) {
    if (headers.isEmpty && rows.isEmpty) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      decoration: BoxDecoration(
        border: Border.all(color: Colors.white24),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
              child: Text(title, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 13)),
            ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: DataTable(
              headingTextStyle: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 12),
              dataTextStyle: const TextStyle(color: Colors.white, fontSize: 12),
              headingRowColor: WidgetStateProperty.all(Colors.white.withAlpha(13)),
              border: TableBorder(horizontalInside: BorderSide(color: Colors.white.withAlpha(20))),
              columns: [for (final h in headers) DataColumn(label: Text(h))],
              rows: [for (final row in rows) DataRow(cells: [for (final c in row) DataCell(Text(c))])],
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Chart Block (bar, line, pie)
// ---------------------------------------------------------------------------

class ChartBlock extends StatelessWidget {
  const ChartBlock({required this.chartType, required this.labels, required this.values, this.title = '', super.key});

  final String chartType;
  final List<String> labels;
  final List<double> values;
  final String title;

  @override
  Widget build(BuildContext context) {
    if (labels.isEmpty || values.isEmpty) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white.withAlpha(8),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white24),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(title, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 13)),
            ),
          SizedBox(height: 200, child: _chart()),
        ],
      ),
    );
  }

  Widget _chart() {
    switch (chartType.toLowerCase()) {
      case 'line':
        return _lineChart();
      case 'pie':
      case 'doughnut':
        return _pieChart();
      default:
        return _barChart();
    }
  }

  Widget _barChart() {
    final maxVal = values.reduce((a, b) => a > b ? a : b).abs().clamp(1.0, double.maxFinite);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        for (var i = 0; i < labels.length && i < values.length; i++)
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                Text(values[i].toStringAsFixed(0), style: const TextStyle(color: Colors.white70, fontSize: 10)),
                Container(
                  height: 100 * (values[i].abs() / maxVal),
                  margin: const EdgeInsets.symmetric(horizontal: 3),
                  decoration: BoxDecoration(
                    color: const Color(0xFF58A6FF).withAlpha(180),
                    borderRadius: const BorderRadius.vertical(top: Radius.circular(4)),
                  ),
                ),
                Text(labels[i], style: const TextStyle(color: Colors.white60, fontSize: 10), overflow: TextOverflow.ellipsis),
              ],
            ),
          ),
      ],
    );
  }

  Widget _lineChart() {
    final maxVal = values.reduce((a, b) => a > b ? a : b).abs().clamp(1.0, double.maxFinite);
    return CustomPaint(
      size: const Size(double.infinity, 200),
      painter: _LineChartPainter(values, maxVal),
      child: const SizedBox.expand(),
    );
  }

  Widget _pieChart() {
    final total = values.fold(0.0, (a, b) => a + b.abs()).clamp(1.0, double.maxFinite);
    return Row(
      children: [
        SizedBox(
          width: 120, height: 120,
          child: CustomPaint(painter: _PieChartPainter(values, total), child: const SizedBox.expand()),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            for (var i = 0; i < labels.length && i < values.length; i++)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(children: [
                  Container(width: 8, height: 8, decoration: BoxDecoration(
                      color: Colors.primaries[i % Colors.primaries.length], shape: BoxShape.circle)),
                  const SizedBox(width: 6),
                  Expanded(child: Text(labels[i], style: const TextStyle(color: Colors.white70, fontSize: 11), overflow: TextOverflow.ellipsis)),
                  Text(values[i].toStringAsFixed(0), style: const TextStyle(color: Colors.white, fontSize: 11)),
                ]),
              ),
          ]),
        ),
      ],
    );
  }
}

class _LineChartPainter extends CustomPainter {
  _LineChartPainter(this.values, this.maxVal);
  final List<double> values;
  final double maxVal;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.length < 2) return;
    final paint = Paint()..color = const Color(0xFF58A6FF)..strokeWidth = 2..style = PaintingStyle.stroke;
    final path = Path();
    for (var i = 0; i < values.length; i++) {
      final x = i / (values.length - 1) * (size.width - 20) + 10;
      final y = size.height - 20 - (values[i].abs() / maxVal) * (size.height - 40);
      if (i == 0) { path.moveTo(x, y); } else { path.lineTo(x, y); }
    }
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _PieChartPainter extends CustomPainter {
  _PieChartPainter(this.values, this.total);
  final List<double> values;
  final double total;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.width / 2;
    var startAngle = -math.pi / 2;
    for (var i = 0; i < values.length; i++) {
      final sweep = (values[i].abs() / total) * 2 * math.pi;
      final paint = Paint()..color = Colors.primaries[i % Colors.primaries.length];
      canvas.drawArc(Rect.fromCircle(center: center, radius: radius), startAngle, sweep, true, paint);
      startAngle += sweep;
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

// ---------------------------------------------------------------------------
// Diagram Block (mermaid-like, rendered as structured text)
// ---------------------------------------------------------------------------

class DiagramBlock extends StatelessWidget {
  const DiagramBlock({required this.content, this.diagramType = 'flowchart', this.title = '', super.key});

  final String content;
  final String diagramType;
  final String title;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 4),
      decoration: BoxDecoration(
        color: const Color(0xFF0D1117),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFF30363D)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: const BoxDecoration(
              color: Color(0xFF161B22),
              borderRadius: BorderRadius.vertical(top: Radius.circular(10)),
            ),
            child: Row(children: [
              const Icon(Icons.account_tree, size: 14, color: Color(0xFF58A6FF)),
              const SizedBox(width: 6),
              Expanded(child: Text(
                title.isNotEmpty ? title : diagramType.toUpperCase(),
                style: const TextStyle(color: Colors.white60, fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: 0.8),
              )),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: SelectableText(content, style: const TextStyle(
                color: Color(0xFFC9D1D9), fontSize: 12, fontFamily: 'monospace', height: 1.6)),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Media Block (image / video with play overlay + download)
// ---------------------------------------------------------------------------

class MediaBlock extends StatefulWidget {
  const MediaBlock({
    required this.url,
    this.mediaType = 'image',
    this.title = '',
    this.caption = '',
    this.source = '',
    super.key,
  });

  final String url;
  final String mediaType;
  final String title;
  final String caption;
  final String source;

  @override
  State<MediaBlock> createState() => _MediaBlockState();
}

class _MediaBlockState extends State<MediaBlock> {
  bool _downloading = false;

  Future<void> _downloadFile() async {
    setState(() => _downloading = true);
    try {
      final response = await http.get(Uri.parse(widget.url));
      if (response.statusCode == 200) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Downloaded to browser downloads'), behavior: SnackBarBehavior.floating),
        );
        // Note: In web, triggering a file save from bytes requires the
        // download_local_file endpoint or a data URL. Open the URL directly.
        if (mounted) launchUrl(Uri.parse(widget.url), mode: LaunchMode.externalApplication);
      } else {
        if (!mounted) return;
        showAppSnackBar(context, 'Download failed (${response.statusCode})', isError: true);
      }
    } catch (e) {
      if (!mounted) return;
      showAppSnackBar(context, 'Could not download: $e', isError: true);
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isVideo = widget.mediaType == 'video' || widget.mediaType == 'mp4';
    final media = isVideo
        ? Stack(
            alignment: Alignment.center,
            children: [
              Image.network(widget.url, fit: BoxFit.cover, width: double.infinity,
                  errorBuilder: (_, __, ___) => _mediaFallback),
              Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(
                  color: Colors.black.withOpacity(0.45),
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.play_circle_fill, color: Colors.white, size: 36),
              ),
              Positioned(
                top: 10,
                right: 10,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: Colors.black.withOpacity(0.55),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.videocam, color: Colors.white, size: 12),
                      const SizedBox(width: 4),
                      Text('${widget.mediaType.toUpperCase()}', style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w600)),
                    ],
                  ),
                ),
              ),
            ],
          )
        : Image.network(widget.url, fit: BoxFit.cover, width: double.infinity,
            errorBuilder: (_, __, ___) => _mediaFallback);

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white24),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.title.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
              child: Text(widget.title, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 13)),
            ),
          Stack(
            children: [
              media,
              if (isVideo || widget.source.isNotEmpty)
                Positioned(
                  left: 10,
                  bottom: 10,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                    decoration: BoxDecoration(
                      color: Colors.black.withOpacity(0.55),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Text(
                      widget.source,
                      style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w500),
                    ),
                  ),
                ),
              Positioned(
                right: 10,
                bottom: 10,
                child: Tooltip(
                  message: 'Download',
                  child: InkWell(
                    onTap: _downloading ? null : _downloadFile,
                    borderRadius: BorderRadius.circular(10),
                    child: Container(
                      padding: const EdgeInsets.all(7),
                      decoration: BoxDecoration(
                        color: Colors.black.withOpacity(0.55),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: _downloading
                          ? const SizedBox(
                              width: 18, height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                            )
                          : const Icon(Icons.download, color: Colors.white, size: 18),
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (widget.caption.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
              child: Text(widget.caption, style: const TextStyle(color: Colors.white70, fontSize: 12, height: 1.4)),
            ),
        ],
      ),
    );
  }

  Widget get _mediaFallback => Container(
        padding: const EdgeInsets.all(16),
        child: Row(children: [
          const Icon(Icons.link, color: Colors.white54),
          const SizedBox(width: 8),
          Expanded(child: Text(widget.url, style: const TextStyle(color: Colors.white54, fontSize: 12), overflow: TextOverflow.ellipsis)),
        ]),
      );
}

// ---------------------------------------------------------------------------
// Plan Block
// ---------------------------------------------------------------------------

class PlanBlock extends StatelessWidget {
  const PlanBlock({required this.title, required this.steps, super.key});

  final String title;
  final List<Map<String, dynamic>> steps;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white.withAlpha(8),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white24),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(title, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 13)),
            ),
          for (var i = 0; i < steps.length; i++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Container(
                  width: 20, height: 20, alignment: Alignment.center,
                  decoration: BoxDecoration(color: const Color(0xFF58A6FF).withAlpha(50), shape: BoxShape.circle),
                  child: Text('${i + 1}', style: const TextStyle(color: Color(0xFF58A6FF), fontSize: 11, fontWeight: FontWeight.w700)),
                ),
                const SizedBox(width: 8),
                Expanded(child: Text(steps[i]['label']?.toString() ?? '', style: const TextStyle(color: Colors.white, fontSize: 13))),
              ]),
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Summary Block
// ---------------------------------------------------------------------------

class SummaryBlock extends StatelessWidget {
  const SummaryBlock({required this.title, required this.items, super.key});

  final String title;
  final List<Map<String, dynamic>> items;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white.withAlpha(8),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white24),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(title, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 13)),
            ),
          for (final item in items)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(children: [
                Expanded(child: Text(item['label']?.toString() ?? '', style: const TextStyle(color: Colors.white70, fontSize: 12))),
                Text(item['value']?.toString() ?? '', style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600)),
              ]),
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Error Block
// ---------------------------------------------------------------------------

class ErrorBlock extends StatelessWidget {
  const ErrorBlock({required this.message, super.key});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.red.withAlpha(20),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.red.withAlpha(60)),
      ),
      child: Row(children: [
        const Icon(Icons.error_outline, color: Colors.redAccent, size: 18),
        const SizedBox(width: 8),
        Expanded(child: Text(message, style: const TextStyle(color: Colors.redAccent, fontSize: 13))),
      ]),
    );
  }
}

// ---------------------------------------------------------------------------
// Artifact Block (downloadable artifact card)
// ---------------------------------------------------------------------------

class ArtifactBlock extends StatefulWidget {
  const ArtifactBlock({
    required this.artifactId,
    required this.title,
    this.kind = 'file',
    this.format = '',
    this.size = 0,
    this.url = '',
    super.key,
  });

  final String artifactId;
  final String title;
  final String kind;
  final String format;
  final int size;
  final String url;

  @override
  State<ArtifactBlock> createState() => _ArtifactBlockState();
}

class _ArtifactBlockState extends State<ArtifactBlock> {
  bool _downloading = false;

  static const _kindIcons = <String, IconData>{
    'video': Icons.videocam,
    'document': Icons.description,
    'sheet': Icons.table_view,
    'zip': Icons.archive,
    'archive': Icons.archive,
    'image': Icons.image,
    'audio': Icons.audiotrack,
  };

  IconData _iconFor(String kind) => _kindIcons[kind.toLowerCase()] ?? Icons.insert_drive_file;

  String _sizeText(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  Future<void> _downloadArtifact() async {
    setState(() => _downloading = true);
    try {
      final apiBase = Uri.base.origin.isNotEmpty ? Uri.base.origin : '';
      final url = '$apiBase/api/v1/artifacts/${widget.artifactId}/export';
      final response = await http.get(Uri.parse(url));
      if (response.statusCode == 200) {
        if (!mounted) return;
        // Open the export URL in a new tab to trigger browser download
        if (mounted) launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
        showAppSnackBar(context, 'Downloading ${widget.title}…');
      } else {
        if (!mounted) return;
        showAppSnackBar(context, 'Download failed', isError: true);
      }
    } catch (e) {
      if (!mounted) return;
      showAppSnackBar(context, 'Could not download: $e', isError: true);
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final icon = _iconFor(widget.kind);
    final hasUrl = widget.url.isNotEmpty;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white.withAlpha(6),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white24),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: AppColors.accent.withOpacity(0.15),
                  borderRadius: BorderRadius.circular(10),
                ),
                alignment: Alignment.center,
                child: Icon(icon, color: AppColors.accent, size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            widget.title.isNotEmpty ? widget.title : 'Untitled artifact',
                            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 14),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: Colors.white.withAlpha(10),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            widget.format.toUpperCase(),
                            style: const TextStyle(color: Color(0xFF8AB4FF), fontSize: 9, fontWeight: FontWeight.w700),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Icon(Icons.insert_drive_file, size: 12, color: Colors.white54),
                        const SizedBox(width: 4),
                        Text(
                          widget.size > 0 ? _sizeText(widget.size) : widget.kind,
                          style: const TextStyle(color: Colors.white54, fontSize: 11),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              Column(
                children: [
                  Tooltip(
                    message: 'Download',
                    child: InkWell(
                      onTap: _downloading ? null : _downloadArtifact,
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: Colors.black.withOpacity(0.4),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: _downloading
                            ? const SizedBox(
                                width: 18, height: 18,
                                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                              )
                            : const Icon(Icons.download, color: Colors.white, size: 18),
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  if (hasUrl)
                    Tooltip(
                      message: 'Open',
                      child: InkWell(
                        onTap: () => launchUrl(Uri.parse(widget.url), mode: LaunchMode.externalApplication),
                        borderRadius: BorderRadius.circular(10),
                        child: Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: Colors.white.withAlpha(8),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Icon(Icons.open_in_new, color: Colors.white60, size: 18),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }
}