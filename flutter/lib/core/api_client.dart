import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;

import '../config/app_config.dart';
import 'api_exception.dart';
import 'sse.dart';

/// Raw response returned by [ApiClient.getBytes] for non-JSON endpoints such
/// as execution log downloads.
class ApiBytesResponse {
  const ApiBytesResponse({
    required this.statusCode,
    required this.bytes,
    required this.headers,
  });

  final int statusCode;
  final List<int> bytes;
  final Map<String, String> headers;

  String get contentType => headers['content-type'] ?? '';

  String get text => utf8.decode(bytes, allowMalformed: true);
}

/// Thin authenticated HTTP client. Access tokens live in memory only.
class ApiClient {
  static const Duration _requestTimeout = Duration(seconds: 20);

  ApiClient({http.Client? client, String? baseUrl, String? devUserId})
      : _client = client ?? http.Client(),
        _baseUrl = baseUrl ?? AppConfig.apiBaseUrl,
        _devUserId = devUserId ?? AppConfig.devUserId;

  final http.Client _client;
  String _baseUrl;
  final String _devUserId;
  final Random _random = Random();
  String? _accessToken;
  String? _backendAuthToken;

  String? get accessToken => _accessToken;

  /// Current backend API base URL (may be updated after discovery).
  String get baseUrl => _baseUrl;

  /// Temporary backend auth token issued by the Cloudflare control plane.
  ///
  /// Sent as `X-Backend-Auth-Token` header on every API request. Separate
  /// from the Supabase access token (which uses `Authorization: Bearer`).
  String? get backendAuthToken => _backendAuthToken;

  /// Underlying HTTP client (used by backend discovery).
  http.Client get httpClient => _client;

  void setAccessToken(String? token) => _accessToken = token;

  /// Set the temporary backend auth token from control plane discovery.
  void setBackendAuthToken(String? token) => _backendAuthToken = token;

  /// Update the backend base URL at runtime (called after backend discovery).
  void setBaseUrl(String url) {
    _baseUrl = url.endsWith('/') ? url.substring(0, url.length - 1) : url;
  }

  Map<String, String> get _headers {
    final headers = <String, String>{
      'Accept': 'application/json',
      'Content-Type': 'application/json',
    };
    final token = _accessToken;
    if (token != null && token.isNotEmpty) {
      headers['Authorization'] = 'Bearer $token';
    }
    final backendToken = _backendAuthToken;
    if (backendToken != null && backendToken.isNotEmpty) {
      headers['x-backend-auth-token'] = backendToken;
    }
    if (_devUserId.isNotEmpty) {
      headers['X-Dev-User-Id'] = _devUserId;
    }
    return headers;
  }

  Uri _uri(String path, [Map<String, String>? query]) {
    final uri = Uri.parse('$_baseUrl$path');
    if (query == null || query.isEmpty) return uri;
    return uri.replace(queryParameters: <String, String>{...uri.queryParameters, ...query});
  }

  Future<dynamic> get(String path, {Map<String, String>? query, Duration? timeout}) =>
      _send('GET', path, query: query, timeout: timeout);

  /// Authenticated GET returning raw bytes and headers. Throws [ApiException]
  /// on non-2xx responses using the same decoding rules as [get].
  Future<ApiBytesResponse> getBytes(
    String path, {
    Map<String, String>? query,
    Duration? timeout,
    String accept = '*/*',
  }) async {
    final effectiveTimeout = timeout ?? _requestTimeout;
    final streamed = await _sendWithRetry(
      () {
        final request = http.Request('GET', _uri(path, query))
          ..headers.addAll(_headers)
          ..headers['Accept'] = accept;
        return request;
      },
      allowRetry: true,
      timeout: effectiveTimeout,
    );
    final response = await http.Response.fromStream(streamed).timeout(effectiveTimeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      _decode(response);
    }
    return ApiBytesResponse(
      statusCode: response.statusCode,
      bytes: response.bodyBytes,
      headers: response.headers,
    );
  }

  Future<dynamic> post(String path, {
    Object? body,
    Map<String, String>? query,
    Duration? timeout,
  }) => _send('POST', path, body: body, query: query, timeout: timeout);

  Future<dynamic> patch(String path, {
    Object? body,
    Map<String, String>? query,
    Duration? timeout,
  }) => _send('PATCH', path, body: body, query: query, timeout: timeout);

  Future<dynamic> put(String path, {
    Object? body,
    Map<String, String>? query,
    Duration? timeout,
  }) => _send('PUT', path, body: body, query: query, timeout: timeout);

  Future<dynamic> delete(String path, {Map<String, String>? query, Duration? timeout}) =>
      _send('DELETE', path, query: query, timeout: timeout);

  Future<dynamic> _send(
    String method,
    String path, {
    Object? body,
    Map<String, String>? query,
    Duration? timeout,
  }) async {
    final effectiveTimeout = timeout ?? _requestTimeout;
    final streamed = await _sendWithRetry(
      () {
        final request = http.Request(method, _uri(path, query))..headers.addAll(_headers);
        if (body != null) request.body = jsonEncode(body);
        return request;
      },
      allowRetry: method == 'GET',
      timeout: effectiveTimeout,
    );
    final response = await http.Response.fromStream(streamed).timeout(effectiveTimeout);
    return _decode(response);
  }

  Future<dynamic> uploadBytes(
    String path, {
    required String field,
    required String filename,
    required List<int> bytes,
    String mimeType = 'application/octet-stream',
    Map<String, String> fields = const <String, String>{},
  }) async {
    final uri = _uri(path);
    final request = http.MultipartRequest('POST', uri)
      ..headers.addAll(_headers)
      ..fields.addAll(fields)
      ..files.add(http.MultipartFile.fromBytes(field, bytes, filename: filename));
    request.headers.remove('Content-Type');
    final streamed = await _client.send(request).timeout(_requestTimeout);
    final response = await http.Response.fromStream(streamed).timeout(_requestTimeout);
    return _decode(response);
  }

  Future<dynamic> uploadBytesDirect(
    String absoluteUrl, {
    required List<int> bytes,
    required Map<String, String> headers,
    Duration? timeout,
  }) async {
    final effectiveTimeout = timeout ?? const Duration(minutes: 10);
    final request = http.Request('PUT', Uri.parse(absoluteUrl))
      ..headers.addAll(headers)
      ..bodyBytes = bytes;
    final streamed = await _client.send(request).timeout(effectiveTimeout);
    final response = await http.Response.fromStream(streamed).timeout(effectiveTimeout);
    return _decode(response);
  }

  Stream<SseEvent> streamEvents(
    String path, {
    Map<String, String>? query,
    String? lastEventId,
  }) async* {
    final request = http.Request('GET', _uri(path, query))
      ..headers.addAll(_headers)
      ..headers['Accept'] = 'text/event-stream'
      ..headers['Cache-Control'] = 'no-cache';
    if (lastEventId != null && lastEventId.isNotEmpty) {
      request.headers['Last-Event-ID'] = lastEventId;
    }
    final streamed = await _client.send(request).timeout(_requestTimeout);
    if (streamed.statusCode < 200 || streamed.statusCode >= 300) {
      final body = await utf8.decoder.bind(streamed.stream).join();
      _decode(http.Response(body, streamed.statusCode, headers: streamed.headers));
    }
    yield* parseSse(streamed.stream);
  }

  Future<http.StreamedResponse> _sendWithRetry(
    http.BaseRequest Function() buildRequest, {
    bool allowRetry = false,
    required Duration timeout,
  }) async {
    const maxAttempts = 3;
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      try {
        final response = await _client.send(buildRequest()).timeout(timeout);
        if (!allowRetry ||
            attempt == maxAttempts - 1 ||
            !_isRetryableStatus(response.statusCode)) {
          return response;
        }
        await response.stream.drain<List<int>>();
      } on TimeoutException {
        if (!allowRetry || attempt == maxAttempts - 1) {
          throw const ApiException(
            'The request timed out. Please try again.',
            statusCode: 408,
            code: 'timeout',
            retryable: true,
          );
        }
      } on http.ClientException {
        if (!allowRetry || attempt == maxAttempts - 1) {
          throw const ApiException(
            'Could not reach the server. Please try again.',
            code: 'network_error',
            retryable: true,
          );
        }
      }
      await _retryDelay(attempt);
    }
    throw const ApiException(
      'Could not reach the server. Please try again.',
      code: 'network_error',
      retryable: true,
    );
  }

  bool _isRetryableStatus(int status) =>
      status == 408 || status == 429 || status >= 500;

  Future<void> _retryDelay(int attempt) async {
    final milliseconds = 250 * (1 << attempt) + _random.nextInt(200);
    await Future<void>.delayed(Duration(milliseconds: milliseconds));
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
    String? correlationId;
    Map<String, dynamic>? details;
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic>) {
        correlationId = decoded['correlation_id']?.toString();
        code = decoded['code']?.toString();
        final error = decoded['error'];
        if (error is Map<String, dynamic>) {
          message = (error['message'] ?? message).toString();
          code = error['code']?.toString() ?? code;
          correlationId = error['correlation_id']?.toString() ?? correlationId;
          final rawDetails = error['details'];
          if (rawDetails is Map<String, dynamic>) details = rawDetails;
        } else if (decoded['msg'] != null) {
          message = decoded['msg'].toString();
        } else if (decoded['message'] != null) {
          message = decoded['message'].toString();
        }
      }
    } catch (_) {}
    throw ApiException(
      message,
      statusCode: response.statusCode,
      code: code,
      correlationId: correlationId,
      details: details,
    );
  }

  void dispose() => _client.close();
}
