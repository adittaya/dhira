class ApiException implements Exception {
  const ApiException(
    this.message, {
    this.statusCode,
    this.code,
    this.correlationId,
    this.details,
    this.retryable = false,
  });

  final String message;
  final int? statusCode;
  final String? code;
  final String? correlationId;
  final Map<String, dynamic>? details;
  final bool retryable;

  bool get isServerError => statusCode != null && statusCode! >= 500;

  bool get isRetryable =>
      retryable ||
      code == 'timeout' ||
      code == 'network_error' ||
      statusCode == 408 ||
      statusCode == 429 ||
      isServerError;

  @override
  String toString() {
    final suffix = <String>[
      if (code != null) code!,
      if (correlationId != null) 'correlation=$correlationId',
    ].join(':');
    return suffix.isEmpty ? message : '$suffix: $message';
  }
}
