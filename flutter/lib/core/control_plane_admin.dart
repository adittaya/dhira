import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'api_exception.dart';

/// Direct admin client for the Cloudflare control plane (`/api/v1/infra/*`).
///
/// Calls go straight to the control-plane Worker base URL (never the backend
/// API) and carry the Supabase access token as `Authorization: Bearer <token>`;
/// admin authorization itself is enforced server-side via ADMIN_ALLOWED_EMAILS.
/// Credential values are write-only: requests never log bodies and responses
/// never contain secret material.
class ControlPlaneAdminClient {
  ControlPlaneAdminClient({
    required String baseUrl,
    required this.accessTokenGetter,
    http.Client? client,
  })  : _client = client ?? http.Client(),
        baseUrl = _trimTrailingSlash(baseUrl);

  final http.Client _client;
  final String baseUrl;
  final String? Function() accessTokenGetter;

  static const Duration _requestTimeout = Duration(seconds: 20);

  static String _trimTrailingSlash(String value) =>
      value.endsWith('/') ? value.substring(0, value.length - 1) : value;

  Uri _uri(String path) => Uri.parse('$baseUrl$path');

  Map<String, String> _headers() {
    final headers = <String, String>{
      'Accept': 'application/json',
      'Content-Type': 'application/json',
    };
    final token = accessTokenGetter();
    if (token != null && token.isNotEmpty) {
      headers['Authorization'] = 'Bearer $token';
    }
    return headers;
  }

  Future<dynamic> get(String path) => _send('GET', path);

  Future<dynamic> put(String path, {Object? body}) => _send('PUT', path, body: body);

  Future<dynamic> post(String path, {Object? body}) => _send('POST', path, body: body);

  /// DELETE with a JSON body (the control plane takes `{keys: [...]}`).
  Future<dynamic> delete(String path, {Object? body}) => _send('DELETE', path, body: body);

  Future<dynamic> _send(String method, String path, {Object? body}) async {
    final request = http.Request(method, _uri(path))..headers.addAll(_headers());
    if (body != null) request.body = jsonEncode(body);
    http.Response response;
    try {
      response = await http.Response.fromStream(await _client.send(request))
          .timeout(_requestTimeout);
    } on TimeoutException {
      throw const ApiException(
        'The request timed out. Please try again.',
        statusCode: 408,
        code: 'timeout',
      );
    } on http.ClientException {
      throw const ApiException(
        'Could not reach the control plane. Please try again.',
        code: 'network_error',
      );
    }
    return _decode(response);
  }

  dynamic _decode(http.Response response) {
    if (response.statusCode >= 200 && response.statusCode < 300) {
      if (response.body.isEmpty) return null;
      try {
        return jsonDecode(utf8.decode(response.bodyBytes));
      } on FormatException {
        return response.body;
      }
    }
    var message = 'Request failed (${response.statusCode})';
    String? code;
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic>) {
        final error = decoded['error'];
        if (error is Map<String, dynamic>) {
          if (error['message'] != null) message = error['message'].toString();
          if (error['code'] != null) code = error['code'].toString();
        } else if (decoded['message'] != null) {
          message = decoded['message'].toString();
          if (decoded['code'] != null) code = decoded['code'].toString();
        }
      }
    } catch (_) {
      // Fall through to the generic status-code message.
    }
    throw ApiException(message, statusCode: response.statusCode, code: code);
  }

  void dispose() => _client.close();
}
