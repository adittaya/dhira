/// User-authenticated backend discovery for the Codespaces runtime.
///
/// Contacts the Cloudflare control plane with the signed-in Supabase user's
/// access token. The control plane provisions/selects a runner and returns the
/// backend URL plus a short-lived BACKEND_AUTH_TOKEN.
///
/// Flow:
///   1. Flutter app POSTs `{}` to `/api/v1/infra/bootstrap` with
///      `Authorization: Bearer <supabase access token>`.
///   2. READY (200) returns backend_url + token immediately.
///   3. PROVISIONING/STARTING/DEPLOYING/VERIFYING (202) returns runner_id and
///      operation_id; the app polls the same endpoint with `{runner_id}` until
///      READY or timeout.
///   4. On sign-out the backend token is revoked through
///      `/api/v1/infra/bootstrap/revoke`.
///
/// Existing Supabase, Tigris, AI provider, MCP credentials are NEVER
/// touched — only the temporary BACKEND_AUTH_TOKEN is managed here.
import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// Result of backend discovery.
class BackendDiscoveryResult {
  const BackendDiscoveryResult({
    required this.backendUrl,
    required this.authToken,
    required this.expiresAt,
    this.runnerId,
    this.operationId,
    this.tokenExpiresAt,
    this.status = 'READY',
  });

  final String backendUrl;
  final String authToken;
  final String expiresAt;
  final String? runnerId;
  final String? operationId;
  final String? tokenExpiresAt;
  final String status;

  /// Whether the token is still valid (not expired).
  bool get isValid {
    if (expiresAt.isEmpty) return true;
    try {
      return DateTime.parse(expiresAt).isAfter(DateTime.now());
    } catch (_) {
      return false;
    }
  }
}

/// Errors thrown during backend discovery.
class BackendDiscoveryException implements Exception {
  const BackendDiscoveryException(this.message, [this.statusCode]);
  final String message;
  final int? statusCode;

  bool get isUnauthorized => statusCode == 401 || statusCode == 403;

  @override
  String toString() =>
      'BackendDiscoveryException: $message${statusCode != null ? ' (status $statusCode)' : ''}';
}

/// Discovers the active Codespaces backend from the Cloudflare control plane.
class BackendDiscovery {
  BackendDiscovery({
    required this.controlPlaneUrl,
    String? userAccessToken,
    String? accessToken,
    http.Client? client,
    this.pollInterval = const Duration(seconds: 5),
    this.maxWait = const Duration(minutes: 15),
    Future<void> Function(Duration)? sleep,
  })  : userAccessToken = (userAccessToken ?? accessToken ?? '').trim(),
        _client = client ?? http.Client(),
        _sleep = sleep ?? _defaultSleep;

  final String controlPlaneUrl;
  final String userAccessToken;
  final http.Client _client;
  final Duration pollInterval;
  final Duration maxWait;
  final Future<void> Function(Duration) _sleep;

  static const Duration _timeout = Duration(seconds: 30);
  static const Set<String> _provisioningStatuses = <String>{
    'PROVISIONING',
    'STARTING',
    'DEPLOYING',
    'VERIFYING',
  };

  static Future<void> _defaultSleep(Duration duration) => Future<void>.delayed(duration);

  String get _baseUrl => controlPlaneUrl.endsWith('/')
      ? controlPlaneUrl.substring(0, controlPlaneUrl.length - 1)
      : controlPlaneUrl;

  Uri _endpoint(String path) => Uri.parse('$_baseUrl$path');

  Map<String, String> _headers(String token) => <String, String>{
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
        'Accept': 'application/json',
      };

  String _tokenForCall(String? overrideToken) {
    final candidate = (overrideToken ?? userAccessToken).trim();
    if (candidate.isNotEmpty) return candidate;
    return '';
  }

  /// Discover the backend URL and token.
  ///
  /// Optionally pass [runnerId] to resume an existing provisioning operation
  /// and [accessToken] to override the configured user token for this call.
  Future<BackendDiscoveryResult> discover({
    String? runnerId,
    String? accessToken,
  }) async {
    final token = _tokenForCall(accessToken);
    final deadline = DateTime.now().add(maxWait);
    var currentRunnerId = runnerId;

    while (true) {
      final body = <String, dynamic>{
        if (currentRunnerId != null && currentRunnerId.isNotEmpty)
          'runner_id': currentRunnerId,
      };
      final http.Response resp;
      try {
        resp = await _client
            .post(
              _endpoint('/api/v1/infra/bootstrap'),
              headers: _headers(token),
              body: jsonEncode(body),
            )
            .timeout(_timeout);
      } on TimeoutException {
        throw const BackendDiscoveryException('Backend discovery timed out.', 408);
      } on http.ClientException catch (exc) {
        throw BackendDiscoveryException('Could not reach the control plane: ${exc.message}');
      }

      final data = _decodeBody(resp);

      if (resp.statusCode == 200) {
        final status = _str(data['status']).toUpperCase();
        if (status.isEmpty || status == 'READY') {
          return _parseReady(data, fallbackRunnerId: currentRunnerId);
        }
        if (_provisioningStatuses.contains(status)) {
          final returnedRunnerId = _str(data['runner_id']);
          if (returnedRunnerId.isNotEmpty) currentRunnerId = returnedRunnerId;
          if (currentRunnerId == null || currentRunnerId.isEmpty) {
            throw BackendDiscoveryException(
              'Backend discovery returned status $status without a runner id.',
              resp.statusCode,
            );
          }
          if (DateTime.now().isAfter(deadline)) {
            throw BackendDiscoveryException(
              'Backend did not become ready within ${maxWait.inMinutes} minutes.',
            );
          }
          await _sleep(pollInterval);
          continue;
        }
        throw BackendDiscoveryException(
          'Backend discovery failed with status $status.',
          resp.statusCode,
        );
      }

      if (resp.statusCode == 202) {
        final status = _str(data['status']).toUpperCase();
        if (status == 'FAILED') {
          throw _exceptionFromBody(resp.statusCode, data);
        }
        final returnedRunnerId = _str(data['runner_id']);
        if (returnedRunnerId.isNotEmpty) currentRunnerId = returnedRunnerId;
        if (currentRunnerId == null || currentRunnerId.isEmpty) {
          throw BackendDiscoveryException(
            'Backend provisioning did not return a runner id.',
            resp.statusCode,
          );
        }
        if (DateTime.now().isAfter(deadline)) {
          throw BackendDiscoveryException(
            'Backend did not become ready within ${maxWait.inMinutes} minutes.',
          );
        }
        await _sleep(pollInterval);
        continue;
      }

      throw _exceptionFromBody(resp.statusCode, data);
    }
  }

  BackendDiscoveryResult _parseReady(
    Map<String, dynamic> data, {
    String? fallbackRunnerId,
  }) {
    final authToken = _str(data['token']);
    final backendUrl = _str(data['backend_url']);
    final expiresAt = _str(data['token_expires_at']).isNotEmpty
        ? _str(data['token_expires_at'])
        : _str(data['expires_at']);
    final runnerId = _str(data['runner_id']).isNotEmpty
        ? _str(data['runner_id'])
        : fallbackRunnerId;

    if (authToken.isEmpty) {
      throw const BackendDiscoveryException('Backend token was not returned.');
    }
    if (backendUrl.isEmpty) {
      throw const BackendDiscoveryException('Backend URL was not returned.');
    }

    return BackendDiscoveryResult(
      backendUrl: backendUrl,
      authToken: authToken,
      expiresAt: expiresAt,
      runnerId: runnerId,
      operationId: _strOrNull(data['operation_id']),
      tokenExpiresAt: _strOrNull(data['token_expires_at']),
    );
  }

  /// Best-effort revocation of a temporary backend token using the current
  /// user's Supabase access token. Never throws.
  Future<void> revoke([String? backendAuthToken]) async {
    final token = (backendAuthToken ?? '').trim();
    if (token.isEmpty) return;
    try {
      await _client
          .post(
            _endpoint('/api/v1/infra/bootstrap/revoke'),
            headers: _headers(_tokenForCall(null)),
            body: jsonEncode(<String, String>{'token': token}),
          )
          .timeout(_timeout);
    } catch (_) {
      // Revocation failure must never block sign-out.
    }
  }

  /// Named alias for [revoke].
  Future<void> revokeToken({required String backendAuthToken}) =>
      revoke(backendAuthToken);

  static Map<String, dynamic> _decodeBody(http.Response response) {
    if (response.bodyBytes.isEmpty) return <String, dynamic>{};
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
      return <String, dynamic>{'message': decoded.toString()};
    } catch (_) {
      final text = utf8.decode(response.bodyBytes, allowMalformed: true).trim();
      if (text.isNotEmpty && response.statusCode < 200 || response.statusCode >= 300) {
        return <String, dynamic>{'message': text};
      }
      return <String, dynamic>{};
    }
  }

  static BackendDiscoveryException _exceptionFromBody(
    int statusCode,
    Map<String, dynamic> data,
  ) {
    final status = _str(data['status']).toUpperCase();
    String? message;
    final error = data['error'];
    if (error is Map) {
      final errorMessage = _str(error['message']);
      final errorCode = _str(error['code']);
      if (errorMessage.isNotEmpty) {
        message = errorMessage;
      } else if (errorCode.isNotEmpty) {
        message = errorCode;
      }
    } else if (error is String && error.trim().isNotEmpty) {
      final rawMessage = _str(data['message']).trim();
      message = rawMessage.isNotEmpty ? rawMessage : error.trim();
    }
    final topMessage = _str(data['message']).trim();
    if ((message == null || message.isEmpty) && topMessage.isNotEmpty) {
      message = topMessage;
    }
    if (message == null || message.isEmpty) {
      message = status == 'FAILED'
          ? 'Backend provisioning failed (status $statusCode).'
          : 'Backend discovery failed with status $statusCode.';
    }
    return BackendDiscoveryException(message, statusCode);
  }

  static String _str(dynamic value) => value == null ? '' : value.toString().trim();

  static String? _strOrNull(dynamic value) {
    if (value == null) return null;
    final text = value.toString().trim();
    return text.isEmpty ? null : text;
  }
}
