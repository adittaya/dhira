import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/api_exception.dart';
import '../../../../theme/app_theme.dart';
import '../../../../widgets/common.dart';
import '../dynamic_component.dart';
import 'upload_support.dart';

/// Contract §2.1 `form`: collect structured input (incl. secure credentials).
/// Pending → validated fields + submit; answered → read-only values with
/// secrets shown as "[STORED]" (contract §6).
class DynamicForm extends StatefulWidget {
  const DynamicForm({required this.spec, super.key});

  final DynamicComponentSpec spec;

  @override
  State<DynamicForm> createState() => _DynamicFormState();
}

class _DynamicFormState extends State<DynamicForm> {
  final Map<String, TextEditingController> _controllers = <String, TextEditingController>{};
  final Map<String, String> _selected = <String, String>{};
  final Map<String, List<String>> _checked = <String, List<String>>{};
  final Map<String, bool> _toggles = <String, bool>{};
  final Map<String, List<StagedFile>> _files = <String, List<StagedFile>>{};
  final Map<String, String> _errors = <String, String>{};
  bool _revealSecret = false;
  bool _submitting = false;
  bool _uploading = false;
  String? _uploadError;

  List<Map<String, dynamic>> get _fields => widget.spec.data['fields'] is List
      ? (widget.spec.data['fields'] as List)
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList()
      : const <Map<String, dynamic>>[];

  String _nameOf(Map<String, dynamic> field) => (field['name'] ?? '').toString();

  String _typeOf(Map<String, dynamic> field) => (field['type'] ?? 'text').toString();

  List<_ChoiceOption> _optionModels(Map<String, dynamic> field) {
    final raw = field['options'];
    if (raw is! List) return const <_ChoiceOption>[];
    final result = <_ChoiceOption>[];
    for (final item in raw) {
      if (item is Map) {
        final label = (item['label'] ?? '').toString();
        final value = (item['value'] ?? label).toString();
        final description = (item['description'] ?? '').toString();
        if (value.trim().isEmpty) continue;
        result.add(_ChoiceOption(
          value: value,
          label: label.trim().isEmpty ? value : label,
          description: description,
        ));
      } else {
        final text = item.toString();
        if (text.trim().isEmpty) continue;
        result.add(_ChoiceOption(value: text, label: text));
      }
    }
    return result;
  }

  List<String> _optionsOf(Map<String, dynamic> field) =>
      _optionModels(field).map((option) => option.value).toList();

  @override
  void initState() {
    super.initState();
    for (final field in _fields) {
      final name = _nameOf(field);
      if (name.isEmpty) continue;
      final fallback = field['default'];
      switch (_typeOf(field)) {
        case 'text':
        case 'textarea':
        case 'number':
        case 'secret':
        case 'date':
          final controller =
              TextEditingController(text: fallback == null ? '' : fallback.toString());
          controller.addListener(() => _clearError(name));
          _controllers[name] = controller;
        case 'select':
        case 'radio':
          final value = fallback?.toString() ?? '';
          if (_optionsOf(field).contains(value)) _selected[name] = value;
        case 'checkbox':
          if (fallback is List) {
            _checked[name] = fallback.map((e) => e.toString()).toList();
          }
        case 'boolean':
          _toggles[name] = fallback == true;
        case 'file':
          break;
      }
    }
  }

  @override
  void dispose() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  void _clearError(String name) {
    if (!mounted || !_errors.containsKey(name)) return;
    setState(() => _errors.remove(name));
  }

  Future<void> _pickDate(Map<String, dynamic> field) async {
    final name = _nameOf(field);
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: now,
      firstDate: DateTime(now.year - 5),
      lastDate: DateTime(now.year + 5),
    );
    if (picked == null || !mounted) return;
    final text = '${picked.year.toString().padLeft(4, '0')}-'
        '${picked.month.toString().padLeft(2, '0')}-'
        '${picked.day.toString().padLeft(2, '0')}';
    setState(() {
      _controllers[name]?.text = text;
      _errors.remove(name);
    });
  }

  Future<void> _pickFiles(Map<String, dynamic> field) async {
    final name = _nameOf(field);
    final multiple = field['multiple'] == true;
    final accept = field['accept'] is List
        ? (field['accept'] as List).map((e) => e.toString()).toList()
        : const <String>[];
    final result = await FilePicker.pickFiles(allowMultiple: multiple, withData: true);
    if (result == null || result.files.isEmpty || !mounted) return;
    setState(() {
      _uploading = true;
      _uploadError = null;
      _errors.remove(name);
    });
    final staged = <StagedFile>[];
    String? error;
    for (final file in result.files) {
      if (!multiple && staged.isNotEmpty) {
        error = 'Only one file is allowed for this field.';
        break;
      }
      if (!matchesAcceptPattern(file.name, dynamicMimeForName(file.name), accept)) {
        error = '${file.name}: file type not accepted.';
        continue;
      }
      try {
        final bytes = await file.xFile.readAsBytes();
        if (!mounted) return;
        staged.add(await uploadDynamicFile(context, filename: file.name, bytes: bytes));
      } on ApiException catch (exc) {
        error = exc.message;
      } catch (_) {
        error = 'Could not upload ${file.name}.';
      }
    }
    if (!mounted) return;
    setState(() {
      _uploading = false;
      _uploadError = error;
      (_files[name] ??= <StagedFile>[]).addAll(staged);
    });
  }

  Future<void> _submit() async {
    final errors = <String, String>{};
    final values = <String, dynamic>{};
    for (final field in _fields) {
      final name = _nameOf(field);
      if (name.isEmpty) continue;
      final required = field['required'] == true;
      switch (_typeOf(field)) {
        case 'text':
        case 'textarea':
        case 'secret':
        case 'date':
          final value = _controllers[name]?.text.trim() ?? '';
          if (required && value.isEmpty) {
            errors[name] = 'This field is required.';
          } else {
            values[name] = value;
          }
        case 'number':
          final raw = _controllers[name]?.text.trim() ?? '';
          if (raw.isEmpty) {
            if (required) errors[name] = 'This field is required.';
          } else {
            final parsed = num.tryParse(raw);
            if (parsed == null) {
              errors[name] = 'Enter a valid number.';
            } else {
              final min = field['min'] is num ? (field['min'] as num).toDouble() : null;
              final max = field['max'] is num ? (field['max'] as num).toDouble() : null;
              final step = field['step'] is num ? (field['step'] as num).toDouble() : null;
              if (min != null && parsed < min) {
                errors[name] = 'Minimum value is $min.';
              } else if (max != null && parsed > max) {
                errors[name] = 'Maximum value is $max.';
              } else if (step != null && step > 0) {
                final remainder = (parsed % step).abs();
                if (remainder > 1e-6 && (step - remainder).abs() > 1e-6) {
                  errors[name] = 'Must be a multiple of $step.';
                } else {
                  values[name] = parsed;
                }
              } else {
                values[name] = parsed;
              }
            }
          }
        case 'select':
        case 'radio':
          final value = _selected[name] ?? '';
          if (required && value.isEmpty) {
            errors[name] = 'Choose an option.';
          } else if (value.isNotEmpty) {
            values[name] = value;
          }
        case 'checkbox':
          final selected = _checked[name] ?? const <String>[];
          if (required && selected.isEmpty) {
            errors[name] = 'Select at least one option.';
          } else if (selected.isNotEmpty) {
            values[name] = selected;
          }
        case 'boolean':
          values[name] = _toggles[name] ?? false;
        case 'file':
          final files = _files[name] ?? const <StagedFile>[];
          if (required && files.isEmpty) {
            errors[name] = 'Attach at least one file.';
          } else if (files.isNotEmpty) {
            values[name] = files.map((file) => file.toJson()).toList();
          }
      }
    }
    if (errors.isNotEmpty) {
      setState(() {
        _errors
          ..clear()
          ..addAll(errors);
      });
      return;
    }
    setState(() => _submitting = true);
    try {
      await widget.spec.onRespond(<String, dynamic>{'values': values});
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final spec = widget.spec;
    if (spec.isResolved) return _resolvedCard(context);
    final submitLabel = (spec.data['submitLabel'] ?? 'Submit').toString();
    final title = (spec.data['title'] ?? '').toString();
    final layout = (spec.data['layout'] ?? 'stacked').toString();
    final fieldWidgets = _fields.map(_buildField).toList();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppTheme.spacing),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (title.isNotEmpty) ...[
              Text(title, style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 6),
            ],
            if (spec.prompt != null && spec.prompt!.isNotEmpty) ...[
              Text(
                spec.prompt!,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.45,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
            ],
            if (layout == 'single')
              _singleLayout(fieldWidgets)
            else
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: fieldWidgets),
            if (_uploadError != null) ...[
              const SizedBox(height: 2),
              Text(_uploadError!, style: const TextStyle(color: AppColors.danger, fontSize: 12)),
            ],
            const SizedBox(height: 8),
            if (_submitting || _uploading) ...[
              const Center(
                child: SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
              const SizedBox(height: 8),
            ],
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: _submitting || _uploading ? null : _submit,
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(44),
                  shape: const StadiumBorder(),
                ),
                child: Text(
                  submitLabel,
                  style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _singleLayout(List<Widget> fieldWidgets) => LayoutBuilder(
        builder: (context, constraints) {
          final columns = constraints.maxWidth >= 560 ? 2 : 1;
          final itemWidth = (constraints.maxWidth - 14 * (columns - 1)) / columns;
          return Wrap(
            spacing: 14,
            children: fieldWidgets
                .map((field) => SizedBox(width: itemWidth, child: field))
                .toList(),
          );
        },
      );

  Widget _buildField(Map<String, dynamic> field) {
    final name = _nameOf(field);
    final type = _typeOf(field);
    final label = (field['label'] ?? name).toString();
    final required = field['required'] == true;
    final help = field['help']?.toString();
    final placeholder = (field['placeholder'] ?? '').toString();
    final error = _errors[name];

    if (type == 'boolean') {
      return SwitchListTile(
        value: _toggles[name] ?? false,
        onChanged: (value) => setState(() => _toggles[name] = value),
        title: Text('$label${required ? ' *' : ''}',
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
        subtitle: help == null || help.isEmpty
            ? null
            : Text(help, style: const TextStyle(fontSize: 12)),
        contentPadding: EdgeInsets.zero,
      );
    }

    Widget control;
    switch (type) {
      case 'textarea':
        control = TextField(
          controller: _controllers[name],
          maxLines: 4,
          decoration: InputDecoration(hintText: placeholder.isEmpty ? null : placeholder),
        );
      case 'number':
        control = TextField(
          controller: _controllers[name],
          keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
          inputFormatters: <TextInputFormatter>[
            FilteringTextInputFormatter.allow(RegExp(r'[0-9eE+\-.,]')),
          ],
          decoration: InputDecoration(hintText: placeholder.isEmpty ? null : placeholder),
        );
      case 'secret':
        control = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _controllers[name],
              obscureText: !_revealSecret,
              decoration: InputDecoration(
                hintText: placeholder.isEmpty ? null : placeholder,
                prefixIcon: const Icon(Icons.lock_outline, size: 18, color: AppColors.quiet),
                suffixIcon: IconButton(
                  onPressed: () => setState(() => _revealSecret = !_revealSecret),
                  icon: Icon(
                    _revealSecret ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                    size: 18,
                  ),
                  tooltip: _revealSecret ? 'Hide value' : 'Show value',
                ),
              ),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                const Icon(Icons.verified_user_outlined, size: 13, color: AppColors.success),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    'Stored securely — encrypted by the server and never shown again.',
                    style: TextStyle(
                      fontSize: 11,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ],
        );
      case 'date':
        control = TextField(
          controller: _controllers[name],
          readOnly: true,
          onTap: () => _pickDate(field),
          decoration: InputDecoration(
            hintText: placeholder.isEmpty ? 'yyyy-mm-dd' : placeholder,
            suffixIcon: const Icon(Icons.calendar_today_outlined, size: 16, color: AppColors.quiet),
          ),
        );
      case 'select':
        final options = _optionModels(field);
        control = DropdownButtonFormField<String>(
          initialValue: _selected[name],
          isExpanded: true,
          decoration: InputDecoration(hintText: placeholder.isEmpty ? 'Select…' : placeholder),
          items: options
              .map((option) => DropdownMenuItem<String>(
                    value: option.value,
                    child: Text(option.label, overflow: TextOverflow.ellipsis),
                  ))
              .toList(),
          onChanged: (value) => setState(() {
            _selected[name] = value ?? '';
            _errors.remove(name);
          }),
        );
      case 'radio':
        final options = _optionModels(field);
        control = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: options.map((option) {
            final selected = _selected[name] == option.value;
            return _choiceTile(
              selected: selected,
              radio: true,
              label: option.label,
              description: option.description,
              onTap: () => setState(() {
                _selected[name] = option.value;
                _errors.remove(name);
              }),
            );
          }).toList(),
        );
      case 'checkbox':
        final options = _optionModels(field);
        final selected = _checked[name] ?? const <String>[];
        control = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: options.map((option) {
            final checked = selected.contains(option.value);
            return _choiceTile(
              selected: checked,
              radio: false,
              label: option.label,
              description: option.description,
              onTap: () => setState(() {
                final next = List<String>.of(_checked[name] ?? <String>[]);
                if (!checked) {
                  next.add(option.value);
                } else {
                  next.remove(option.value);
                }
                _checked[name] = next;
                _errors.remove(name);
              }),
            );
          }).toList(),
        );
      case 'file':
        control = _fileControl(field, name);
      case 'text':
      default:
        control = TextField(
          controller: _controllers[name],
          decoration: InputDecoration(hintText: placeholder.isEmpty ? null : placeholder),
        );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '$label${required ? ' *' : ''}',
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          control,
          if (help != null && help.isNotEmpty) ...[
            const SizedBox(height: 5),
            Text(
              help,
              style: TextStyle(
                fontSize: 11,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
          if (error != null) ...[
            const SizedBox(height: 5),
            Text(error, style: const TextStyle(fontSize: 11, color: AppColors.danger)),
          ],
        ],
      ),
    );
  }

  Widget _choiceTile({
    required bool selected,
    required bool radio,
    required String label,
    required String description,
    required VoidCallback onTap,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final icon = radio
        ? (selected ? Icons.radio_button_checked : Icons.radio_button_unchecked)
        : (selected ? Icons.check_circle : Icons.circle_outlined);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 11),
          decoration: BoxDecoration(
            color: selected ? scheme.onSurface.withOpacity(0.05) : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected ? scheme.onSurface.withOpacity(0.75) : scheme.outlineVariant,
              width: selected ? 1.4 : 1,
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 21, color: selected ? scheme.onSurface : scheme.onSurfaceVariant),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label, style: const TextStyle(fontSize: 13, height: 1.35)),
                    if (description.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        description,
                        style: TextStyle(fontSize: 11, height: 1.35, color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _fileControl(Map<String, dynamic> field, String name) {
    final staged = _files[name] ?? const <StagedFile>[];
    final multiple = field['multiple'] == true;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        OutlinedButton.icon(
          onPressed: _uploading ? null : () => _pickFiles(field),
          icon: const Icon(Icons.attach_file, size: 18),
          label: Text(multiple ? 'Choose files' : 'Choose file'),
        ),
        if (staged.isNotEmpty) ...[
          const SizedBox(height: 8),
          ...staged.asMap().entries.map(
                (entry) => Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    children: [
                      const Icon(Icons.insert_drive_file_outlined,
                          size: 16, color: AppColors.quiet),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '${entry.value.name} · ${formatDynamicBytes(entry.value.size)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        onPressed: () => setState(() => _files[name]?.removeAt(entry.key)),
                        icon: const Icon(Icons.close, size: 15, color: AppColors.danger),
                        tooltip: 'Remove',
                      ),
                    ],
                  ),
                ),
              ),
        ],
      ],
    );
  }

  Widget _resolvedCard(BuildContext context) {
    final spec = widget.spec;
    final rawValues = spec.response?['values'];
    final values = rawValues is Map
        ? Map<String, dynamic>.from(rawValues)
        : const <String, dynamic>{};
    final answered = spec.status == 'answered';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppTheme.spacing),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                StatusChip(
                  label: spec.status,
                  tone: answered ? StatusTone.success : StatusTone.neutral,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    answered ? 'Form submitted' : 'Form no longer active',
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            ..._fields.map((field) {
              final name = _nameOf(field);
              final label = (field['label'] ?? name).toString();
              final display = _displayValue(_typeOf(field), values[name]);
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 120,
                      child: Text(
                        label,
                        style: TextStyle(
                          fontSize: 12,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: SelectableText(
                        display,
                        style: const TextStyle(fontSize: 13, height: 1.4),
                      ),
                    ),
                  ],
                ),
              );
            }),
          ],
        ),
      ),
    );
  }

  String _displayValue(String type, dynamic value) {
    if (type == 'secret') return '[STORED]';
    if (value == null) return '—';
    if (type == 'boolean') return value == true ? 'Yes' : 'No';
    if (value is List) {
      return value.map((entry) {
        if (entry is Map) {
          final name = (entry['name'] ?? '').toString();
          final size = entry['size'];
          final suffix = size is num ? ' · ${formatDynamicBytes(size.toInt())}' : '';
          return '$name$suffix';
        }
        return entry.toString();
      }).join(', ');
    }
    return value.toString();
  }
}

class _ChoiceOption {
  const _ChoiceOption({required this.value, required this.label, this.description = ''});

  final String value;
  final String label;
  final String description;
}
