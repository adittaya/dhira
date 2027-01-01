import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../../../core/api_exception.dart';
import '../../../../theme/app_theme.dart';
import '../../../../widgets/common.dart';
import '../dynamic_component.dart';
import 'upload_support.dart';

/// Contract §2.9 `file_input`: upload interface. Files go through the
/// EXISTING workspace uploads endpoint; the response carries file refs only
/// ({name, size?, url?, mime?} — never binaries).
class DynamicFileInput extends StatefulWidget {
  const DynamicFileInput({required this.spec, super.key});

  final DynamicComponentSpec spec;

  @override
  State<DynamicFileInput> createState() => _DynamicFileInputState();
}

class _DynamicFileInputState extends State<DynamicFileInput> {
  final List<StagedFile> _staged = <StagedFile>[];
  bool _uploading = false;
  bool _submitting = false;
  String? _error;

  List<String> get _accept => widget.spec.data['accept'] is List
      ? (widget.spec.data['accept'] as List).map((e) => e.toString()).toList()
      : const <String>[];

  bool get _multiple => widget.spec.data['multiple'] == true;

  int? get _maxBytes =>
      widget.spec.data['maxBytes'] is num ? (widget.spec.data['maxBytes'] as num).toInt() : null;

  Future<void> _pick() async {
    final result = await FilePicker.pickFiles(allowMultiple: _multiple, withData: true);
    if (result == null || result.files.isEmpty || !mounted) return;
    setState(() {
      _uploading = true;
      _error = null;
    });
    String? error;
    for (final file in result.files) {
      if (!mounted) return;
      if (!_multiple && _staged.isNotEmpty) {
        error = 'Only one file is allowed.';
        break;
      }
      if (!matchesAcceptPattern(file.name, dynamicMimeForName(file.name), _accept)) {
        error = '${file.name}: file type not accepted.';
        continue;
      }
      try {
        final bytes = await file.xFile.readAsBytes();
        if (!mounted) return;
        final maxBytes = _maxBytes;
        if (maxBytes != null && bytes.length > maxBytes) {
          error = '${file.name} is larger than ${formatDynamicBytes(maxBytes)}.';
          continue;
        }
        _staged.add(await uploadDynamicFile(context, filename: file.name, bytes: bytes));
      } on ApiException catch (exc) {
        error = exc.message;
      } catch (_) {
        error = 'Could not upload ${file.name}.';
      }
    }
    if (!mounted) return;
    setState(() {
      _uploading = false;
      _error = error;
    });
  }

  Future<void> _submit() async {
    setState(() => _submitting = true);
    try {
      await widget.spec.onRespond(<String, dynamic>{
        'files': _staged.map((file) => file.toJson()).toList(),
      });
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final spec = widget.spec;
    final data = spec.data;
    final title = data['title']?.toString();
    final label = (data['label'] ?? 'Upload files').toString();
    final hint = data['hint']?.toString();
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;

    if (spec.isResolved) {
      final files = spec.response?['files'] is List
          ? (spec.response!['files'] as List)
              .whereType<Map>()
              .map((row) => StagedFile.fromJson(Map<String, dynamic>.from(row)))
              .toList()
          : const <StagedFile>[];
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(AppTheme.spacing),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const StatusChip(label: 'submitted', tone: StatusTone.success),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      title?.isNotEmpty == true ? title! : label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: muted),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (files.isEmpty)
                Text('No files were attached.', style: TextStyle(fontSize: 12, color: muted))
              else
                ...files.map((file) => _fileRow(file, onRemove: null)),
            ],
          ),
        ),
      );
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppTheme.spacing),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (title != null && title.isNotEmpty) ...[
              Text(title, style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 8),
            ],
            if (spec.prompt != null && spec.prompt!.isNotEmpty) ...[
              Text(
                spec.prompt!,
                style: TextStyle(fontSize: 12, height: 1.45, color: muted),
              ),
              const SizedBox(height: 8),
            ],
            Text(
              label,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
            if (hint != null && hint.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(hint, style: TextStyle(fontSize: 11, color: muted)),
            ],
            const SizedBox(height: 10),
            InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: _uploading || _submitting ? null : _pick,
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 12),
                decoration: BoxDecoration(
                  color: AppColors.elevated.withOpacity(0.5),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.accent.withOpacity(0.45)),
                ),
                child: Column(
                  children: [
                    const Icon(Icons.upload_file, size: 26, color: AppColors.accent),
                    const SizedBox(height: 8),
                    Text(
                      _uploading ? 'Uploading…' : 'Choose ${_multiple ? 'files' : 'file'}',
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                    ),
                    if (_maxBytes != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        'Max ${formatDynamicBytes(_maxBytes!)} per file',
                        style: TextStyle(fontSize: 10, color: muted),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(_error!, style: const TextStyle(fontSize: 12, color: AppColors.danger)),
            ],
            if (_staged.isNotEmpty) ...[
              const SizedBox(height: 10),
              ..._staged.asMap().entries.map(
                    (entry) => _fileRow(
                      entry.value,
                      onRemove: _uploading || _submitting
                          ? null
                          : () => setState(() => _staged.removeAt(entry.key)),
                    ),
                  ),
            ],
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (_submitting) ...[
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 10),
                ],
                FilledButton.icon(
                  onPressed: _staged.isEmpty || _uploading || _submitting ? null : _submit,
                  icon: const Icon(Icons.check, size: 18),
                  label: const Text('Submit'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _fileRow(StagedFile file, {VoidCallback? onRemove}) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(
          children: [
            const Icon(Icons.insert_drive_file_outlined, size: 16, color: AppColors.quiet),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '${file.name} · ${formatDynamicBytes(file.size)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12),
              ),
            ),
            if (onRemove != null)
              IconButton(
                visualDensity: VisualDensity.compact,
                onPressed: onRemove,
                icon: const Icon(Icons.close, size: 15, color: AppColors.danger),
                tooltip: 'Remove',
              ),
          ],
        ),
      );
}