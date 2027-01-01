import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../theme/app_theme.dart';

List<Map<String, dynamic>> _mapList(dynamic value) {
  if (value is! List) return const <Map<String, dynamic>>[];
  return value
      .whereType<Map>()
      .map((row) => Map<String, dynamic>.from(row))
      .toList();
}

String _str(dynamic value) => value == null ? '' : value.toString();

double _num(dynamic value, [double fallback = 0]) {
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value.trim()) ?? fallback;
  return fallback;
}

bool _truthy(dynamic value, {bool fallback = false}) {
  if (value is bool) return value;
  if (value is String) {
    final lower = value.trim().toLowerCase();
    if (lower == 'true' || lower == '1' || lower == 'yes') return true;
    if (lower == 'false' || lower == '0' || lower == 'no') return false;
  }
  return value == null ? fallback : value != 0;
}

String _itemLabel(Map<String, dynamic> item) {
  final label = _str(item['label']).trim();
  if (label.isNotEmpty) return label;
  final title = _str(item['title']).trim();
  if (title.isNotEmpty) return title;
  return _str(item['name']).trim();
}

Color _toneColor(String? tone) => switch ((tone ?? '').toLowerCase()) {
      'success' || 'done' || 'completed' || 'paid' || 'positive' => AppColors.success,
      'warning' || 'pending' || 'active' => AppColors.accent,
      'danger' || 'error' || 'failed' || 'negative' => AppColors.danger,
      _ => AppColors.quiet,
    };

BoxDecoration _panelDecoration(BuildContext context, {Color? borderColor}) {
  final scheme = Theme.of(context).colorScheme;
  return BoxDecoration(
    color: Color.lerp(scheme.surface, scheme.onSurface, 0.035),
    borderRadius: BorderRadius.circular(16),
    border: Border.all(color: borderColor ?? scheme.outlineVariant),
  );
}

String _formatNumber(double value, {int? decimals}) {
  if (!value.isFinite) return '—';
  final places = decimals ?? (value == value.roundToDouble() ? 0 : 2);
  final fixed = value.toStringAsFixed(places.clamp(0, 6));
  final parts = fixed.split('.');
  final whole = parts.first;
  final sign = whole.startsWith('-') ? '-' : '';
  final digits = sign.isEmpty ? whole : whole.substring(1);
  final grouped = digits.replaceAllMapped(
    RegExp(r'\B(?=(\d{3})+(?!\d))'),
    (match) => ',',
  );
  return parts.length == 1 ? '$sign$grouped' : '$sign$grouped.${parts[1]}';
}

String _formatInputValue(Map<String, dynamic> input, double value) {
  final decimals = input['decimals'] is num
      ? (input['decimals'] as num).toInt()
      : ((input['step'] is num && (input['step'] as num) < 1) ? 2 : 0);
  return '${_str(input['prefix'])}${_formatNumber(value, decimals: decimals)}${_str(input['suffix'])}';
}

// ---------------------------------------------------------------------------
// Draft message card
// ---------------------------------------------------------------------------

class StructuredMessageCard extends StatefulWidget {
  const StructuredMessageCard({required this.data, this.onUseText, super.key});

  final Map<String, dynamic> data;
  final ValueChanged<String>? onUseText;

  @override
  State<StructuredMessageCard> createState() => _StructuredMessageCardState();
}

class _StructuredMessageCardState extends State<StructuredMessageCard> {
  bool _copied = false;

  Future<void> _copy(String content) async {
    await Clipboard.setData(ClipboardData(text: content));
    if (!mounted) return;
    setState(() => _copied = true);
    Future<void>.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final content = _str(widget.data['content']);
    final title = _str(widget.data['title']).trim().isEmpty ? 'Message' : _str(widget.data['title']).trim();
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 4),
      decoration: _panelDecoration(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 8, 6, 4),
            child: Row(
              children: [
                Icon(Icons.chat_bubble_outline, size: 16, color: scheme.onSurfaceVariant),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    style: TextStyle(
                      color: scheme.onSurfaceVariant,
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: _copied ? 'Copied' : 'Copy message',
                  onPressed: () => _copy(content),
                  icon: Icon(
                    _copied ? Icons.check : Icons.content_copy,
                    size: 18,
                    color: _copied ? AppColors.success : scheme.onSurfaceVariant,
                  ),
                ),
                if (widget.onUseText != null)
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: 'Use message',
                    onPressed: () => widget.onUseText!(content),
                    icon: Icon(Icons.send_outlined, size: 19, color: scheme.onSurface),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 2, 14, 16),
            child: SelectableText(
              content,
              style: TextStyle(color: scheme.onSurface, fontSize: 14, height: 1.55),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Metric cards
// ---------------------------------------------------------------------------

class StructuredMetrics extends StatelessWidget {
  const StructuredMetrics({required this.data, super.key});

  final Map<String, dynamic> data;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final items = _mapList(data['items']);
    final title = _str(data['title']);
    if (items.isEmpty) return const SizedBox.shrink();
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.all(14),
      decoration: _panelDecoration(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title.isNotEmpty) ...[
            Text(title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
            const SizedBox(height: 10),
          ],
          LayoutBuilder(
            builder: (context, constraints) {
              final columns = constraints.maxWidth >= 300 && items.length > 1 ? 2 : 1;
              final width = columns == 2 ? (constraints.maxWidth - 10) / 2 : constraints.maxWidth;
              return Wrap(
                spacing: 10,
                runSpacing: 10,
                children: items
                    .map((item) => SizedBox(
                          width: width,
                          child: Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: _toneColor(_str(item['tone'])).withOpacity(0.08),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: scheme.outlineVariant),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _itemLabel(item),
                                  style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant, height: 1.3),
                                ),
                                const SizedBox(height: 5),
                                Text(
                                  _str(item['value']),
                                  style: TextStyle(
                                    fontSize: 20,
                                    fontWeight: FontWeight.w700,
                                    color: _str(item['tone']).isEmpty
                                        ? scheme.onSurface
                                        : _toneColor(_str(item['tone'])),
                                  ),
                                ),
                                if (_str(item['change']).isNotEmpty) ...[
                                  const SizedBox(height: 4),
                                  Text(
                                    _str(item['change']),
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      color: _toneColor(_str(item['tone']).isEmpty ? 'success' : _str(item['tone'])),
                                    ),
                                  ),
                                ],
                                if (_str(item['detail']).isNotEmpty) ...[
                                  const SizedBox(height: 3),
                                  Text(
                                    _str(item['detail']),
                                    style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant, height: 1.3),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ))
                    .toList(),
              );
            },
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Progress / budget bars
// ---------------------------------------------------------------------------

class StructuredProgress extends StatelessWidget {
  const StructuredProgress({required this.data, super.key});

  final Map<String, dynamic> data;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final items = _mapList(data['items']);
    if (items.isEmpty) return const SizedBox.shrink();
    final title = _str(data['title']);
    final subtitle = _str(data['subtitle']);
    final badge = _str(data['badge']);
    final headerValue = _str(data['header_value']);
    final footerLabel = _str(data['footer_label']);
    final footerValue = _str(data['footer_value']);
    var maxValue = 0.0;
    for (final item in items) {
      final itemMax = _num(item['max']);
      maxValue = math.max(maxValue, itemMax > 0 ? itemMax : _num(item['value']));
    }
    if (maxValue <= 0) maxValue = 1;

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.all(16),
      decoration: _panelDecoration(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title.isNotEmpty)
            Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
          if (badge.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: AppColors.success.withOpacity(0.16),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Text(
                badge,
                style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: AppColors.success),
              ),
            ),
          ],
          if (headerValue.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(headerValue, style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w700, height: 1.15)),
          ],
          if (subtitle.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(subtitle, style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant, height: 1.4)),
          ],
          const SizedBox(height: 14),
          for (final item in items) ...[
            Row(
              children: [
                Expanded(
                  child: Text(
                    _itemLabel(item),
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, height: 1.3),
                  ),
                ),
                if (_str(item['detail']).isNotEmpty) ...[
                  const SizedBox(width: 8),
                  Text(_str(item['detail']), style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
                ],
              ],
            ),
            const SizedBox(height: 7),
            ClipRRect(
              borderRadius: BorderRadius.circular(5),
              child: LinearProgressIndicator(
                value: (_num(item['value']) / maxValue).clamp(0.0, 1.0),
                minHeight: 7,
                backgroundColor: scheme.outlineVariant.withOpacity(0.65),
                valueColor: AlwaysStoppedAnimation<Color>(
                  _str(item['tone']).isEmpty ? AppColors.success : _toneColor(_str(item['tone'])),
                ),
              ),
            ),
            const SizedBox(height: 13),
          ],
          if (footerLabel.isNotEmpty || footerValue.isNotEmpty) ...[
            const Divider(height: 12),
            Row(
              children: [
                Expanded(
                  child: Text(
                    footerLabel,
                    style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                  ),
                ),
                Text(
                  footerValue,
                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Interactive checklist
// ---------------------------------------------------------------------------

class StructuredChecklist extends StatefulWidget {
  const StructuredChecklist({required this.data, super.key});

  final Map<String, dynamic> data;

  @override
  State<StructuredChecklist> createState() => _StructuredChecklistState();
}

class _StructuredChecklistState extends State<StructuredChecklist> {
  late List<bool> _done;

  List<Map<String, dynamic>> get _items => _mapList(widget.data['items']);

  @override
  void initState() {
    super.initState();
    _done = _items.map((item) => _truthy(item['done'])).toList();
  }

  @override
  void didUpdateWidget(covariant StructuredChecklist oldWidget) {
    super.didUpdateWidget(oldWidget);
    final items = _items;
    if (_done.length != items.length) {
      _done = List<bool>.generate(
        items.length,
        (index) => index < _done.length ? _done[index] : _truthy(items[index]['done']),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final items = _items;
    if (items.isEmpty) return const SizedBox.shrink();
    final title = _str(widget.data['title']).trim().isEmpty
        ? 'Checklist'
        : _str(widget.data['title']).trim();
    final showProgress = _truthy(
      widget.data.containsKey('show_progress')
          ? widget.data['show_progress']
          : widget.data['showProgress'],
      fallback: true,
    );
    final completed = _done.where((value) => value).length;
    final percent = items.isEmpty ? 0 : (completed / items.length * 100).round();

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.all(16),
      decoration: _panelDecoration(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
              ),
              if (showProgress)
                Text(
                  '$percent%',
                  style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: AppColors.success),
                ),
            ],
          ),
          if (showProgress) ...[
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(5),
              child: LinearProgressIndicator(
                value: items.isEmpty ? 0 : completed / items.length,
                minHeight: 7,
                backgroundColor: scheme.outlineVariant.withOpacity(0.65),
                valueColor: const AlwaysStoppedAnimation<Color>(AppColors.success),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '$completed of ${items.length} completed',
              style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
            ),
          ],
          const SizedBox(height: 10),
          for (var i = 0; i < items.length; i++)
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => setState(() => _done[i] = !_done[i]),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 7),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      _done[i] ? Icons.check_circle : Icons.circle_outlined,
                      size: 21,
                      color: _done[i] ? scheme.onSurface : scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _itemLabel(items[i]),
                            style: TextStyle(
                              fontSize: 13,
                              height: 1.35,
                              color: _done[i] ? scheme.onSurfaceVariant : scheme.onSurface,
                              decoration: _done[i] ? TextDecoration.lineThrough : null,
                            ),
                          ),
                          if (_str(items[i]['detail']).isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(
                              _str(items[i]['detail']),
                              style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant, height: 1.35),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Interactive calculator
// ---------------------------------------------------------------------------

class StructuredCalculator extends StatefulWidget {
  const StructuredCalculator({required this.data, super.key});

  final Map<String, dynamic> data;

  @override
  State<StructuredCalculator> createState() => _StructuredCalculatorState();
}

class _StructuredCalculatorState extends State<StructuredCalculator> {
  final Map<String, double> _values = <String, double>{};

  List<Map<String, dynamic>> get _inputs => _mapList(widget.data['inputs']);
  List<Map<String, dynamic>> get _outputs => _mapList(widget.data['outputs']);

  @override
  void initState() {
    super.initState();
    _reset();
  }

  @override
  void didUpdateWidget(covariant StructuredCalculator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.data != widget.data) {
      final known = _inputs.map((input) => _str(input['id'])).toSet();
      _values.removeWhere((key, _) => !known.contains(key));
      for (final input in _inputs) {
        final id = _str(input['id']);
        if (id.isNotEmpty && !_values.containsKey(id)) {
          _values[id] = _initialValue(input);
        }
      }
    }
  }

  double _initialValue(Map<String, dynamic> input) {
    final min = _num(input['min']);
    final max = _num(input['max'], 100);
    final explicit = input.containsKey('default') ? input['default'] : input['value'];
    if (explicit is num) return explicit.toDouble().clamp(min, max).toDouble();
    if (explicit is String) {
      final parsed = double.tryParse(explicit);
      if (parsed != null) return parsed.clamp(min, max).toDouble();
    }
    if (input.containsKey('min')) return min;
    return (min + max) / 2;
  }

  void _reset() {
    _values
      ..clear()
      ..addEntries(
        _inputs.map((input) => MapEntry(_str(input['id']), _initialValue(input))),
      );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final inputs = _inputs;
    final outputs = _outputs;
    final title = _str(widget.data['title']);
    final note = _str(widget.data['note']);
    final resetLabel = _str(widget.data['reset_label']).trim().isEmpty
        ? _str(widget.data['resetLabel']).trim()
        : _str(widget.data['reset_label']).trim();
    if (inputs.isEmpty && outputs.isEmpty) return const SizedBox.shrink();

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.all(16),
      decoration: _panelDecoration(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title.isNotEmpty) ...[
            Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
            const SizedBox(height: 12),
          ],
          for (final input in inputs) _buildInput(context, input, scheme),
          if (outputs.isNotEmpty) ...[
            const SizedBox(height: 4),
            LayoutBuilder(
              builder: (context, constraints) {
                final columns = constraints.maxWidth >= 300 && outputs.length > 1 ? 2 : 1;
                final width = columns == 2 ? (constraints.maxWidth - 10) / 2 : constraints.maxWidth;
                return Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: outputs
                      .map((output) => SizedBox(width: width, child: _buildOutput(context, output, scheme)))
                      .toList(),
                );
              },
            ),
          ],
          if (note.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(note, style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant, height: 1.4)),
          ],
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => setState(_reset),
              icon: const Icon(Icons.refresh, size: 16),
              label: Text(resetLabel.isEmpty ? 'Reset' : resetLabel),
              style: TextButton.styleFrom(foregroundColor: scheme.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInput(BuildContext context, Map<String, dynamic> input, ColorScheme scheme) {
    final id = _str(input['id']);
    final min = _num(input['min']);
    final max = _num(input['max'], 100);
    final step = _num(input['step'], 1);
    final value = (_values[id] ?? _initialValue(input)).clamp(min, max).toDouble();
    final divisions = step > 0 && max > min ? ((max - min) / step).round() : null;
    final help = _str(input['help']);

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  _itemLabel(input),
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                _formatInputValue(input, value),
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
              ),
            ],
          ),
          Slider(
            value: value,
            min: min,
            max: max > min ? max : min + 1,
            divisions: divisions != null && divisions > 0 ? divisions : null,
            activeColor: AppColors.accent,
            onChanged: (next) => setState(() {
              final upper = max > min ? max : min + 1;
              final snapped = divisions != null && divisions > 0
                  ? min + ((next - min) / step).round() * step
                  : next;
              _values[id] = snapped.clamp(min, upper).toDouble();
            }),
          ),
          if (help.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(help, style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
            ),
        ],
      ),
    );
  }

  Widget _buildOutput(BuildContext context, Map<String, dynamic> output, ColorScheme scheme) {
    final expression = _str(output['expression']);
    double? result;
    try {
      result = _CalcParser(expression, _values).parse();
    } catch (_) {
      result = null;
    }
    final prefix = _str(output['prefix']);
    final suffix = _str(output['suffix']);
    final decimals = output['decimals'] is num ? (output['decimals'] as num).toInt() : null;
    final valueText = result == null
        ? '—'
        : '$prefix${_formatNumber(result, decimals: decimals)}$suffix';
    final tone = _str(output['tone']);
    final help = _str(output['help']);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: _toneColor(tone).withOpacity(tone.isEmpty ? 0.05 : 0.09),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _itemLabel(output),
            style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant, height: 1.3),
          ),
          const SizedBox(height: 4),
          Text(
            valueText,
            style: TextStyle(
              fontSize: 19,
              fontWeight: FontWeight.w700,
              color: tone.isEmpty ? scheme.onSurface : _toneColor(tone),
            ),
          ),
          if (help.isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(help, style: TextStyle(fontSize: 10, color: scheme.onSurfaceVariant, height: 1.3)),
          ],
        ],
      ),
    );
  }
}

class _CalcParser {
  _CalcParser(this.source, this.variables) {
    _tokens = _tokenize(source);
  }

  final String source;
  final Map<String, double> variables;
  late final List<_CalcToken> _tokens;
  int _pos = 0;

  double parse() {
    final value = _expression();
    if (_pos < _tokens.length) {
      throw FormatException('Unexpected token ${_tokens[_pos].text}');
    }
    return value;
  }

  double _expression() {
    var value = _term();
    while (_pos < _tokens.length && (_tokens[_pos].text == '+' || _tokens[_pos].text == '-')) {
      final op = _tokens[_pos++].text;
      final right = _term();
      value = op == '+' ? value + right : value - right;
    }
    return value;
  }

  double _term() {
    var value = _factor();
    while (_pos < _tokens.length &&
        (_tokens[_pos].text == '*' || _tokens[_pos].text == '/' || _tokens[_pos].text == '%')) {
      final op = _tokens[_pos++].text;
      final right = _factor();
      if (op == '*') {
        value *= right;
      } else if (right == 0) {
        value = 0;
      } else if (op == '/') {
        value /= right;
      } else {
        value %= right;
      }
    }
    return value;
  }

  double _factor() {
    if (_pos < _tokens.length) {
      final token = _tokens[_pos];
      if (token.text == '+' || token.text == '-') {
        _pos++;
        final value = _factor();
        return token.text == '-' ? -value : value;
      }
    }
    return _primary();
  }

  double _primary() {
    if (_pos >= _tokens.length) throw const FormatException('Unexpected end of expression');
    final token = _tokens[_pos++];
    if (token.isNumber) return token.number;
    if (token.isIdentifier) {
      if (_pos < _tokens.length && _tokens[_pos].text == '(') {
        _pos++;
        final args = <double>[];
        if (_pos < _tokens.length && _tokens[_pos].text != ')') {
          args.add(_expression());
          while (_pos < _tokens.length && _tokens[_pos].text == ',') {
            _pos++;
            args.add(_expression());
          }
        }
        if (_pos >= _tokens.length || _tokens[_pos].text != ')') {
          throw const FormatException('Missing closing parenthesis');
        }
        _pos++;
        return _callFunction(token.text, args);
      }
      return variables[token.text] ?? 0;
    }
    if (token.text == '(') {
      final value = _expression();
      if (_pos >= _tokens.length || _tokens[_pos].text != ')') {
        throw const FormatException('Missing closing parenthesis');
      }
      _pos++;
      return value;
    }
    throw FormatException('Unexpected token ${token.text}');
  }

  double _callFunction(String name, List<double> args) {
    if (args.isEmpty) throw FormatException('$name requires an argument');
    switch (name) {
      case 'round':
        return args.first.roundToDouble();
      case 'floor':
        return args.first.floorToDouble();
      case 'ceil':
        return args.first.ceilToDouble();
      case 'abs':
        return args.first.abs();
      case 'sqrt':
        return math.sqrt(math.max(0, args.first));
      case 'min':
        return args.reduce(math.min);
      case 'max':
        return args.reduce(math.max);
      default:
        throw FormatException('Unknown function $name');
    }
  }

  static List<_CalcToken> _tokenize(String input) {
    final tokens = <_CalcToken>[];
    var i = 0;
    while (i < input.length) {
      final char = input[i];
      if (char.trim().isEmpty) {
        i++;
        continue;
      }
      if (_isDigit(char) || (char == '.' && i + 1 < input.length && _isDigit(input[i + 1]))) {
        final start = i;
        i++;
        while (i < input.length && (_isDigit(input[i]) || input[i] == '.')) {
          i++;
        }
        final text = input.substring(start, i);
        final number = double.tryParse(text);
        if (number == null) throw FormatException('Invalid number $text');
        tokens.add(_CalcToken.number(number));
        continue;
      }
      if (_isIdentifierStart(char)) {
        final start = i;
        i++;
        while (i < input.length && _isIdentifierPart(input[i])) {
          i++;
        }
        tokens.add(_CalcToken.identifier(input.substring(start, i)));
        continue;
      }
      if ('+-*/%(),'.contains(char)) {
        tokens.add(_CalcToken.operator(char));
        i++;
        continue;
      }
      throw FormatException('Unsupported character $char');
    }
    return tokens;
  }

  static bool _isDigit(String char) => char.codeUnitAt(0) >= 48 && char.codeUnitAt(0) <= 57;
  static bool _isIdentifierStart(String char) {
    final code = char.codeUnitAt(0);
    return (code >= 65 && code <= 90) || (code >= 97 && code <= 122) || char == '_';
  }

  static bool _isIdentifierPart(String char) => _isIdentifierStart(char) || _isDigit(char);
}

class _CalcToken {
  _CalcToken.number(this.number)
      : text = number.toString(),
        isNumber = true,
        isIdentifier = false;

  _CalcToken.identifier(this.text)
      : number = 0,
        isNumber = false,
        isIdentifier = true;

  _CalcToken.operator(this.text)
      : number = 0,
        isNumber = false,
        isIdentifier = false;

  final String text;
  final double number;
  final bool isNumber;
  final bool isIdentifier;
}

// ---------------------------------------------------------------------------
// Source citation pills
// ---------------------------------------------------------------------------

class StructuredSources extends StatelessWidget {
  const StructuredSources({required this.data, super.key});

  final Map<String, dynamic> data;

  Future<void> _open(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme) return;
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final items = _mapList(data['items']);
    final title = _str(data['title']);
    if (items.isEmpty) return const SizedBox.shrink();
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title.isNotEmpty) ...[
            Text(title, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: scheme.onSurfaceVariant)),
            const SizedBox(height: 6),
          ],
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: items.map((item) {
              final label = _itemLabel(item);
              final domain = _str(item['domain']).trim().isEmpty ? _str(item['source']).trim() : _str(item['domain']).trim();
              final url = _str(item['url']).trim();
              final text = domain.isEmpty ? label : (label.isEmpty ? domain : '$label · $domain');
              final chip = Container(
                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                decoration: BoxDecoration(
                  color: scheme.outlineVariant.withOpacity(0.28),
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: scheme.outlineVariant),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.link, size: 13, color: scheme.onSurfaceVariant),
                    const SizedBox(width: 5),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 210),
                      child: Text(
                        text.isEmpty ? url : text,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: scheme.onSurfaceVariant),
                      ),
                    ),
                  ],
                ),
              );
              if (url.isEmpty) return chip;
              return InkWell(
                borderRadius: BorderRadius.circular(18),
                onTap: () => _open(url),
                child: chip,
              );
            }).toList(),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Vertical workflow / activity
// ---------------------------------------------------------------------------

class StructuredFlow extends StatelessWidget {
  const StructuredFlow({required this.data, this.arrows = true, super.key});

  final Map<String, dynamic> data;
  final bool arrows;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final items = _mapList(data['steps'] ?? data['items']);
    final title = _str(data['title']);
    final subtitle = _str(data['subtitle']);
    if (items.isEmpty) return const SizedBox.shrink();
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.all(14),
      decoration: _panelDecoration(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title.isNotEmpty) ...[
            Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
          ],
          if (subtitle.isNotEmpty) ...[
            Text(subtitle, style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant, height: 1.4)),
            const SizedBox(height: 10),
          ],
          for (var i = 0; i < items.length; i++) ...[
            _FlowNode(item: items[i], index: i, arrows: arrows),
            if (arrows && i != items.length - 1)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 7),
                child: Icon(Icons.arrow_downward, size: 18, color: scheme.onSurfaceVariant),
              )
            else if (i != items.length - 1)
              const SizedBox(height: 8),
          ],
        ],
      ),
    );
  }
}

class _FlowNode extends StatelessWidget {
  const _FlowNode({required this.item, required this.index, required this.arrows});

  final Map<String, dynamic> item;
  final int index;
  final bool arrows;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final status = _str(item['status']).toLowerCase();
    final isSuccess = status == 'done' || status == 'success' || status == 'completed' || status == 'paid';
    final isFailed = status == 'failed' || status == 'error' || status == 'danger';
    final borderColor = isSuccess
        ? AppColors.success
        : isFailed
            ? AppColors.danger
            : scheme.outlineVariant;
    final label = _itemLabel(item);
    final detail = _str(item['detail']).trim().isNotEmpty ? _str(item['detail']).trim() : _str(item['subtitle']).trim();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: scheme.outlineVariant.withOpacity(0.18),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: borderColor, width: isSuccess || isFailed ? 1.4 : 1),
      ),
      child: Column(
        children: [
          if (!arrows)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 24,
                  child: Text(
                    '${index + 1}.',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: scheme.onSurfaceVariant),
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, height: 1.3)),
                      if (detail.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(detail, style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant, height: 1.4)),
                      ],
                    ],
                  ),
                ),
              ],
            )
          else ...[
            Text(
              label,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700, height: 1.3),
            ),
            if (detail.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                detail,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant, height: 1.4),
              ),
            ],
          ],
        ],
      ),
    );
  }
}
