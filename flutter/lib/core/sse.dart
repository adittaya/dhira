import 'dart:convert';

class SseEvent {
  const SseEvent({this.id, this.event, required this.data, this.retry});

  final String? id;
  final String? event;
  final String data;
  final int? retry;
}

class _SseState {
  String data = '';
  String? id;
  String? event;
  int? retry;

  void line(String line) {
    if (line.isEmpty) return;
    if (line.startsWith(':')) return;
    final colon = line.indexOf(':');
    final field = colon < 0 ? line : line.substring(0, colon);
    var value = colon < 0 ? '' : line.substring(colon + 1);
    if (value.startsWith(' ')) value = value.substring(1);
    switch (field) {
      case 'data':
        data = data.isEmpty ? value : '$data\n$value';
      case 'id':
        id = value;
      case 'event':
        event = value;
      case 'retry':
        retry = int.tryParse(value);
    }
  }

  SseEvent? take() {
    if (data.isEmpty) return null;
    final emitted = SseEvent(id: id, event: event, data: data, retry: retry);
    data = '';
    id = null;
    event = null;
    retry = null;
    return emitted;
  }
}

Stream<SseEvent> parseSse(Stream<List<int>> bytes) async* {
  final state = _SseState();
  var buffer = '';
  String? lastId;
  await for (final chunk in utf8.decoder.bind(bytes)) {
    buffer += chunk;
    while (true) {
      final newline = buffer.indexOf('\n');
      if (newline < 0) break;
      var line = buffer.substring(0, newline);
      buffer = buffer.substring(newline + 1);
      if (line.endsWith('\r')) line = line.substring(0, line.length - 1);
      if (line.isEmpty) {
        final emitted = state.take();
        if (emitted != null) {
          final event = emitted.id == null && lastId != null
              ? SseEvent(
                  id: lastId,
                  event: emitted.event,
                  data: emitted.data,
                  retry: emitted.retry,
                )
              : emitted;
          if (event.id != null) lastId = event.id;
          yield event;
        }
        continue;
      }
      state.line(line);
    }
  }
  var tail = buffer;
  if (tail.endsWith('\r')) tail = tail.substring(0, tail.length - 1);
  if (tail.isNotEmpty) state.line(tail);
  final emitted = state.take();
  if (emitted != null) {
    final event = emitted.id == null && lastId != null
        ? SseEvent(id: lastId, event: emitted.event, data: emitted.data, retry: emitted.retry)
        : emitted;
    if (event.id != null) lastId = event.id;
    yield event;
  }
}
