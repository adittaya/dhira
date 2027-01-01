import 'package:flutter/material.dart';

import '../../../../core/api_exception.dart';
import '../../../../core/app_scope.dart';

/// One staged/uploaded file reference (contract §2.1 form file values and
/// §2.9 file_input response entries: {name, size?, url?, mime?}).
class StagedFile {
  StagedFile({
    required this.name,
    required this.size,
    this.url,
    this.mimeType,
    this.uploadId,
    this.storageKey,
  });

  factory StagedFile.fromJson(Map<String, dynamic> json) => StagedFile(
        name: (json['name'] ?? '').toString(),
        size: json['size'] is num ? (json['size'] as num).toInt() : 0,
        url: json['url']?.toString(),
        mimeType: (json['mime'] ?? json['mime_type'])?.toString(),
        uploadId: json['upload_id']?.toString(),
        storageKey: json['storage_key']?.toString(),
      );

  final String name;
  final int size;
  final String? url;
  final String? mimeType;
  final String? uploadId;
  final String? storageKey;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'name': name,
        'size': size,
        if (url != null && url!.isNotEmpty) 'url': url,
        if (mimeType != null && mimeType!.isNotEmpty) 'mime': mimeType,
        if (uploadId != null && uploadId!.isNotEmpty) 'upload_id': uploadId,
        if (storageKey != null && storageKey!.isNotEmpty) 'storage_key': storageKey,
      };
}

String formatDynamicBytes(int bytes) {
  if (bytes >= 1024 * 1024 * 1024) {
    return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(1)} GB';
  }
  if (bytes >= 1024 * 1024) return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  return '$bytes B';
}

String dynamicMimeForName(String name) {
  switch (name.split('.').last.toLowerCase()) {
    case 'png':
      return 'image/png';
    case 'jpg':
    case 'jpeg':
      return 'image/jpeg';
    case 'gif':
      return 'image/gif';
    case 'webp':
      return 'image/webp';
    case 'pdf':
      return 'application/pdf';
    case 'txt':
    case 'md':
      return 'text/plain';
    case 'json':
      return 'application/json';
    case 'csv':
      return 'text/csv';
    case 'mp4':
      return 'video/mp4';
    case 'mp3':
    case 'wav':
      return 'audio/mpeg';
    default:
      return 'application/octet-stream';
  }
}

/// Checks a file against contract `accept` patterns (mime types, `type/*`
/// groups, or `*.ext` globs). Empty patterns accept everything.
bool matchesAcceptPattern(String fileName, String mimeType, List<String> patterns) {
  if (patterns.isEmpty) return true;
  final ext = fileName.contains('.') ? fileName.split('.').last.toLowerCase() : '';
  final mime = mimeType.toLowerCase();
  for (final raw in patterns) {
    final pattern = raw.trim().toLowerCase();
    if (pattern.isEmpty) continue;
    if (pattern == '*/*' || pattern == '*') return true;
    if (pattern.startsWith('*.')) {
      if (ext.isNotEmpty && ext == pattern.substring(2)) return true;
      continue;
    }
    if (pattern.endsWith('/*')) {
      if (mime.startsWith(pattern.substring(0, pattern.length - 1))) return true;
      continue;
    }
    if (mime == pattern) return true;
    if (ext.isNotEmpty && ext == pattern) return true;
  }
  return false;
}

StagedFile _stagedFromUpload(Map<String, dynamic> json, String filename, int size) => StagedFile(
      name: (json['name'] ?? json['file_name'] ?? filename).toString(),
      size: json['size'] is num ? (json['size'] as num).toInt() : size,
      url: (json['download_url'] ?? json['url'])?.toString(),
      mimeType: (json['mime'] ?? json['mime_type'])?.toString(),
      uploadId: (json['upload_id'] ?? json['id'])?.toString(),
      storageKey: json['storage_key']?.toString(),
    );

Future<StagedFile> uploadDynamicFile(
  BuildContext context, {
  required String filename,
  required List<int> bytes,
  String? mimeType,
}) async {
  final app = context.app;
  final workspace = app.workspace;
  if (workspace == null) {
    throw const ApiException('Select a workspace before uploading files.', code: 'no_workspace');
  }
  final effectiveMime = mimeType ?? dynamicMimeForName(filename);
  try {
    final presigned = await app.api.post(
      '/api/v1/workspaces/${workspace.id}/uploads/presign',
      body: <String, dynamic>{
        'file_name': filename,
        'mime_type': effectiveMime,
        'size': bytes.length,
      },
    );
    if (presigned is! Map) {
      throw const ApiException('Direct upload response was invalid.', code: 'direct_upload_unavailable');
    }
    final data = Map<String, dynamic>.from(presigned);
    final uploadUrl = data['upload_url']?.toString() ?? '';
    final uploadId = data['upload_id']?.toString() ?? '';
    if (uploadUrl.isEmpty || uploadId.isEmpty) {
      throw const ApiException('Direct upload response was incomplete.', code: 'direct_upload_unavailable');
    }
    final headers = <String, String>{};
    final rawHeaders = data['headers'];
    if (rawHeaders is Map) {
      rawHeaders.forEach((key, value) {
        headers[key.toString()] = value.toString();
      });
    }
    await app.api.uploadBytesDirect(
      uploadUrl,
      bytes: bytes,
      headers: headers,
    );
    final completed = await app.api.post('/api/v1/uploads/$uploadId/complete');
    if (completed is Map) {
      return _stagedFromUpload(Map<String, dynamic>.from(completed), filename, bytes.length);
    }
    return StagedFile(
      name: filename,
      size: bytes.length,
      mimeType: effectiveMime,
      uploadId: uploadId,
      storageKey: data['storage_key']?.toString(),
    );
  } on ApiException catch (exc) {
    if (exc.code != 'direct_upload_unavailable' && exc.code != 'storage_upload_url_failed') {
      rethrow;
    }
  }
  final result = await app.api.uploadBytes(
    '/api/v1/workspaces/${workspace.id}/uploads',
    field: 'file',
    filename: filename,
    bytes: bytes,
    mimeType: effectiveMime,
  );
  if (result is Map) {
    return _stagedFromUpload(Map<String, dynamic>.from(result), filename, bytes.length);
  }
  return StagedFile(name: filename, size: bytes.length, mimeType: effectiveMime);
}