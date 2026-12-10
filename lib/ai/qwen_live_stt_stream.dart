import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'stt_types.dart';

typedef QwenWebSocketConnector =
    WebSocketChannel Function(Uri uri, Map<String, dynamic> headers);

/// Qwen3.8-Omni-Flash Realtime API STT over WebSocket (`api-ws/v1/realtime`).
///
/// 1. Connect to `wss://dashscope.aliyuncs.com/api-ws/v1/realtime?model=qwen3.8-omni-flash-realtime`
///    with `Authorization: Bearer <apiKey>`
/// 2. On `session.created`, send `session.update` enabling `input_audio_transcription`
/// 3. Stream 16kHz PCM16 LE chunks via `input_audio_buffer.append`
/// 4. Read `conversation.item.input_audio_transcription.delta` / `.completed`
/// 5. End with `input_audio_buffer.commit`
class QwenOmniLiveSttStreamSession implements SttStreamSession {
  QwenOmniLiveSttStreamSession({
    required this.apiKey,
    this.sampleRate = 16000,
    this.model = defaultModel,
    QwenWebSocketConnector? connector,
  }) : _connector =
           connector ??
           ((uri, headers) => IOWebSocketChannel.connect(uri, headers: headers));

  static const defaultModel = 'qwen3.8-omni-flash-realtime';

  final String apiKey;
  final int sampleRate;
  final String model;
  final QwenWebSocketConnector _connector;

  WebSocketChannel? _channel;
  StreamSubscription? _sub;
  final _events = StreamController<SttStreamEvent>.broadcast();
  final _pcmBuf = BytesBuilder(copy: false);
  final StringBuffer _committed = StringBuffer();
  String _currentTurn = '';
  Completer<void>? _ready;
  Completer<SttStreamEvent>? _doneWait;
  bool _opened = false;
  bool _serverReady = false;
  bool _closing = false;
  bool _finishing = false;
  int _sentAudioBytes = 0;

  int get chunkBytes => sampleRate * 2 ~/ 10; // 100 ms

  @override
  Stream<SttStreamEvent> get events => _events.stream;
  @override
  bool get isOpen => _opened && !_closing;
  @override
  bool get isServerReady => _serverReady;

  Uri get _uri => Uri.parse(
    'wss://dashscope.aliyuncs.com/api-ws/v1/realtime'
    '?model=${Uri.encodeQueryComponent(model)}',
  );

  Map<String, dynamic> get _sessionUpdatePayload => {
    'type': 'session.update',
    'session': {
      'modalities': ['text'],
      'input_audio_format': 'pcm16',
      'input_audio_transcription': {
        'model': 'qwen3-asr-flash-realtime',
      },
      'turn_detection': {'type': 'server_vad'},
    },
  };

  @visibleForTesting
  Map<String, dynamic> get sessionUpdatePayloadForTesting =>
      _sessionUpdatePayload;

  String get _fullText {
    final base = _committed.toString().trim();
    final cur = _currentTurn.trim();
    if (base.isEmpty) return cur;
    if (cur.isEmpty) return base;
    return '$base $cur'.trim();
  }

  @override
  Future<void> start({Duration timeout = const Duration(seconds: 15)}) async {
    if (_opened) return;
    _closing = false;
    _finishing = false;
    _serverReady = false;
    _sentAudioBytes = 0;
    _committed.clear();
    _currentTurn = '';
    _ready = Completer<void>();
    _doneWait = null;

    debugPrint('[QwenLive] connect model=$model');
    try {
      _channel = _connector(_uri, {'Authorization': 'Bearer $apiKey'});
      _opened = true;
      _sub = _channel!.stream.listen(
        _onMessage,
        onError: (Object e) {
          debugPrint('[QwenLive] error: $e');
          _emit(SttStreamEvent(type: 'error', error: '$e'));
          if (!(_ready?.isCompleted ?? true)) {
            _ready!.completeError(e);
          }
          final d = _doneWait;
          if (d != null && !d.isCompleted) {
            d.complete(SttStreamEvent(type: 'error', error: '$e'));
          }
        },
        onDone: () {
          debugPrint('[QwenLive] socket done');
          _opened = false;
          _serverReady = false;
          _emit(const SttStreamEvent(type: 'closed'));
          if (!(_ready?.isCompleted ?? true)) {
            _ready!.completeError(
              StateError('Qwen Live WS closed before session.created'),
            );
          }
          final d = _doneWait;
          if (d != null && !d.isCompleted) {
            d.complete(
              SttStreamEvent(
                type: 'done',
                text: normalizeSttText(_fullText),
                isFinal: true,
                speechFinal: true,
              ),
            );
          }
        },
        cancelOnError: false,
      );
    } catch (e) {
      _opened = false;
      rethrow;
    }

    try {
      await _ready!.future.timeout(timeout);
    } on TimeoutException {
      await close();
      throw TimeoutException('Qwen Live setup timeout');
    }
  }

  void _onMessage(dynamic data) {
    String? raw;
    if (data is String) {
      raw = data;
    } else if (data is List<int>) {
      raw = utf8.decode(data, allowMalformed: true);
    }
    if (raw == null || raw.isEmpty) return;

    Map<String, dynamic> json;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      json = Map<String, dynamic>.from(decoded);
    } catch (_) {
      return;
    }

    final type = '${json['type'] ?? ''}';
    if (type == 'error' || json['error'] is Map) {
      final err = json['error'] is Map ? json['error'] as Map : const {};
      final msg = '${err['code'] ?? ''} ${err['message'] ?? ''}'.trim();
      if (_finishing &&
          (msg.contains('buffer too small') || msg.contains('have no audio'))) {
        final d = _doneWait;
        if (d != null && !d.isCompleted) {
          d.complete(
            SttStreamEvent(
              type: 'done',
              text: normalizeSttText(_fullText),
              isFinal: true,
              speechFinal: true,
            ),
          );
        }
        return;
      }
      final detail = msg.isEmpty ? 'Qwen Live error' : msg;
      _emit(SttStreamEvent(type: 'error', error: detail));
      if (!(_ready?.isCompleted ?? true)) {
        _ready!.completeError(StateError(detail));
      }
      return;
    }

    if (type == 'session.created') {
      try {
        _channel?.sink.add(jsonEncode(_sessionUpdatePayload));
      } catch (e) {
        debugPrint('[QwenLive] session.update fail: $e');
      }
      _serverReady = true;
      if (!(_ready?.isCompleted ?? true)) _ready!.complete();
      _emit(const SttStreamEvent(type: 'created'));
      return;
    }

    if (type == 'conversation.item.input_audio_transcription.delta' ||
        type == 'transcription.delta') {
      final delta = '${json['delta'] ?? json['text'] ?? ''}';
      if (delta.isNotEmpty) {
        _currentTurn = '$_currentTurn$delta';
        final rendered = normalizeSttText(_fullText);
        if (rendered.isNotEmpty) {
          _emit(
            SttStreamEvent(
              type: 'partial',
              text: rendered,
              isFinal: false,
              speechFinal: false,
            ),
          );
        }
      }
      return;
    }

    if (type == 'conversation.item.input_audio_transcription.completed' ||
        type == 'transcription.completed') {
      final tx = '${json['transcript'] ?? json['text'] ?? ''}'.trim();
      final chunk = tx.isNotEmpty ? tx : _currentTurn.trim();
      if (chunk.isNotEmpty) {
        if (_committed.isNotEmpty) _committed.write(' ');
        _committed.write(chunk);
        _currentTurn = '';
        final rendered = normalizeSttText(_fullText);
        if (rendered.isNotEmpty) {
          _emit(
            SttStreamEvent(
              type: 'partial',
              text: rendered,
              isFinal: true,
              speechFinal: true,
            ),
          );
        }
      }
      return;
    }

    if (type == 'conversation.item.input_audio_transcription.failed') {
      final err = json['error'] is Map ? json['error'] as Map : const {};
      final msg = '${err['code'] ?? ''} ${err['message'] ?? ''}'.trim();
      if (msg.isNotEmpty) {
        _emit(SttStreamEvent(type: 'error', error: msg));
      }
    }
  }

  void _emit(SttStreamEvent e) {
    if (!_events.isClosed) _events.add(e);
  }

  @override
  void sendPcm(Uint8List pcm16le) {
    if (!_opened || _closing || !_serverReady || pcm16le.isEmpty) return;
    _pcmBuf.add(pcm16le);
    _flushChunks(force: false);
  }

  void _flushChunks({required bool force}) {
    final ch = _channel;
    if (ch == null) return;
    final target = chunkBytes;
    while (_pcmBuf.length >= target) {
      final all = _pcmBuf.toBytes();
      final chunk = Uint8List.sublistView(all, 0, target);
      final rest = Uint8List.sublistView(all, target);
      _pcmBuf.clear();
      if (rest.isNotEmpty) _pcmBuf.add(rest);
      _sendAudioChunk(ch, chunk);
    }
    if (force && _pcmBuf.length > 0) {
      final rem = _pcmBuf.toBytes();
      _pcmBuf.clear();
      _sendAudioChunk(ch, rem);
    }
  }

  void _sendAudioChunk(WebSocketChannel ch, Uint8List chunk) {
    try {
      _sentAudioBytes += chunk.length;
      ch.sink.add(
        jsonEncode({
          'type': 'input_audio_buffer.append',
          'audio': base64Encode(chunk),
        }),
      );
    } catch (e) {
      debugPrint('[QwenLive] send fail: $e');
    }
  }

  @override
  void finalizeUtterance() {}

  @override
  Future<SttStreamEvent?> finish({
    Duration timeout = const Duration(seconds: 4),
  }) async {
    if (!_opened) return null;
    _finishing = true;
    _flushChunks(force: true);
    if (_sentAudioBytes < chunkBytes) {
      final text = normalizeSttText(_fullText);
      await close();
      if (text.isEmpty) return null;
      final ev = SttStreamEvent(
        type: 'done',
        text: text,
        isFinal: true,
        speechFinal: true,
      );
      _emit(ev);
      return ev;
    }
    _doneWait = Completer<SttStreamEvent>();
    try {
      _channel?.sink.add(jsonEncode({'type': 'input_audio_buffer.commit'}));
    } catch (e) {
      debugPrint('[QwenLive] commit fail: $e');
    }

    try {
      final wait = timeout < const Duration(seconds: 4)
          ? timeout
          : const Duration(seconds: 3);
      return await _doneWait!.future.timeout(wait);
    } on TimeoutException {
      final text = normalizeSttText(_fullText);
      if (text.isNotEmpty) {
        final ev = SttStreamEvent(
          type: 'done',
          text: text,
          isFinal: true,
          speechFinal: true,
        );
        _emit(ev);
        return ev;
      }
      return null;
    } finally {
      await close();
    }
  }

  @override
  Future<void> close() async {
    if (_closing) return;
    _closing = true;
    _serverReady = false;
    _opened = false;
    _pcmBuf.clear();
    try {
      await _sub?.cancel();
    } catch (_) {}
    _sub = null;
    try {
      await _channel?.sink.close();
    } catch (_) {}
    _channel = null;
  }

  @override
  Future<void> dispose() async {
    await close();
    if (!_events.isClosed) await _events.close();
  }
}
