import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:dhira/core/api_exception.dart';
import 'package:dhira/core/sse.dart';

void main() {
  test('parseSse emits named events with ids and data', () async {
    final bytes = Stream<List<int>>.fromIterable([
      utf8.encode('id: 1\nevent: assistant.delta\ndata: {"content":"Hi"}\n\n'),
      utf8.encode('id: 2\nevent: run.finished\ndata: {"status":"completed"}\n\n'),
    ]);

    final events = await parseSse(bytes).toList();

    expect(events, hasLength(2));
    expect(events.first.id, '1');
    expect(events.first.event, 'assistant.delta');
    expect(events.first.data, '{"content":"Hi"}');
    expect(events.last.id, '2');
    expect(events.last.event, 'run.finished');
  });

  test('parseSse emits event at EOF without trailing blank line', () async {
    final bytes = Stream<List<int>>.fromIterable([
      utf8.encode('id: 9\nevent: run.finished\ndata: {"status":"completed"}'),
    ]);

    final events = await parseSse(bytes).toList();

    expect(events, hasLength(1));
    expect(events.single.id, '9');
    expect(events.single.event, 'run.finished');
    expect(events.single.data, '{"status":"completed"}');
  });

  test('parseSse handles chunk-split data lines', () async {
    final bytes = Stream<List<int>>.fromIterable([
      utf8.encode('id: 3\nevent: assistant.delta\ndata: {"content":"Hel'),
      utf8.encode('lo"}\n\n'),
    ]);

    final events = await parseSse(bytes).toList();

    expect(events, hasLength(1));
    expect(events.single.id, '3');
    expect(events.single.event, 'assistant.delta');
    expect(events.single.data, '{"content":"Hello"}');
  });

  test('ApiException classifies retryable failures and correlation ids', () {
    final server = ApiException('failed', statusCode: 503, code: 'server_error');
    final client = ApiException(
      'bad request',
      statusCode: 400,
      code: 'bad_request',
      correlationId: 'cid-1',
    );

    expect(server.isRetryable, isTrue);
    expect(client.isRetryable, isFalse);
    expect(client.correlationId, 'cid-1');
    expect(client.toString(), contains('cid-1'));
  });
}
