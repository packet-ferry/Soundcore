import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'stt_types.dart';

typedef LiveWebSocketConnector = WebSocketChannel Function(Uri uri);

/// Gemini Live API real-time STT over WebSocket (`BidiGenerateContent`).
///
/// 1. Connect to `BidiGenerateContent?key=...`
/// 2. Send `setup` with `inputAudioTranscription: {}`
/// 3. Stream 16kHz PCM16 LE chunks via `realtimeInput.audio`
/// 4. Read `serverContent.inputTranscription` updates
/// 5. End with `realtimeInput.audioStreamEnd: true`
class GeminiLiveSttStreamSession implements SttStreamSession {
  GeminiLiveSttStreamSession({
    required this.apiKey,
    this.sampleRate = 16000,
    this.model = defaultModel,
    LiveWebSocketConnector? connector,
  }) : _connector = connector ?? ((uri) => IOWebSocketChannel.connect(uri));

  static const defaultModel = 'gemini-3.5-transcribe-live';
  static const fallbackModel = 'gemini-3.8-live';

  final String apiKey;
  final int sampleRate;
  final String model;
  final LiveWebSocketConnector _connector;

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

  int get chunkBytes => sampleRate * 2 ~/ 10; // 100 ms

  @override
  Stream<SttStreamEvent> get events => _events.stream;
  @override
  bool get isOpen => _opened && !_closing;
  @override
  bool get isServerReady => _serverReady;

  Uri get _uri => Uri.parse(
    'wss://generativelanguage.googleapis.com/ws/'
    'google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent'
    '?key=${Uri.encodeQueryComponent(apiKey)}',
  );

  Map<String, dynamic> get _setupPayload => {
    'setup': {
      'model': model.startsWith('models/') ? model : 'models/$model',
      'generationConfig': {
        'responseModalities': ['AUDIO'],
      },
      'systemInstruction': {
        'parts': [
          {
            'text':
                'You are a silent transcription listener. Never speak or interrupt the user.',
          },
        ],
      },
      'inputAudioTranscription': <String, dynamic>{},
    },
  };

  @visibleForTesting
  Map<String, dynamic> get setupPayloadForTesting => _setupPayload;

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
    _serverReady = false;
    _committed.clear();
    _currentTurn = '';
    _ready = Completer<void>();
    _doneWait = null;

    debugPrint('[GeminiLive] connect model=$model');
    try {
      _channel = _connector(_uri);
      _opened = true;
      _sub = _channel!.stream.listen(
        _onMessage,
        onError: (Object e) {
          debugPrint('[GeminiLive] error: $e');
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
          debugPrint('[GeminiLive] socket done');
          _opened = false;
          _serverReady = false;
          _emit(const SttStreamEvent(type: 'closed'));
          if (!(_ready?.isCompleted ?? true)) {
            _ready!.completeError(
              StateError('Gemini Live WS closed before setupComplete'),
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

      _channel!.sink.add(jsonEncode(_setupPayload));
    } catch (e) {
      _opened = false;
      rethrow;
    }

    try {
      await _ready!.future.timeout(timeout);
    } on TimeoutException {
      await close();
      throw TimeoutException('Gemini Live setup timeout');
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

    if (json['error'] is Map) {
      final err = json['error'] as Map;
      final msg = '${err['code'] ?? ''} ${err['message'] ?? ''}'.trim();
      _emit(SttStreamEvent(type: 'error', error: msg.isEmpty ? 'Gemini Live error' : msg));
      if (!(_ready?.isCompleted ?? true)) {
        _ready!.completeError(StateError(msg));
      }
      return;
    }

    if (json.containsKey('setupComplete')) {
      _serverReady = true;
      if (!(_ready?.isCompleted ?? true)) _ready!.complete();
      _emit(const SttStreamEvent(type: 'created'));
      return;
    }

    final serverContent = json['serverContent'];
    if (serverContent is! Map) return;

    final interimTx = serverContent['interimInputTranscription'];
    if (interimTx is Map) {
      final interimText = '${interimTx['text'] ?? ''}'.trim();
      if (interimText.isNotEmpty) {
        _currentTurn = interimText;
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
    }

    final inputTx = serverContent['inputTranscription'];
    if (inputTx is Map) {
      final chunk = '${inputTx['text'] ?? ''}';
      final finished = inputTx['finished'] == true;
      if (chunk.isNotEmpty) {
        if (finished) {
          if (_committed.isNotEmpty) _committed.write(' ');
          _committed.write(chunk.trim());
          _currentTurn = '';
        } else {
          _currentTurn = '$_currentTurn$chunk';
        }
        final rendered = normalizeSttText(_fullText);
        if (rendered.isNotEmpty) {
          _emit(
            SttStreamEvent(
              type: 'partial',
              text: rendered,
              isFinal: finished,
              speechFinal: finished,
            ),
          );
        }
      } else if (finished && _currentTurn.trim().isNotEmpty) {
        if (_committed.isNotEmpty) _committed.write(' ');
        _committed.write(_currentTurn.trim());
        _currentTurn = '';
      }
    }

    if (serverContent['turnComplete'] == true &&
        _currentTurn.trim().isNotEmpty) {
      if (_committed.isNotEmpty) _committed.write(' ');
      _committed.write(_currentTurn.trim());
      _currentTurn = '';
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
      ch.sink.add(
        jsonEncode({
          'realtimeInput': {
            'audio': {
              'mimeType': 'audio/pcm;rate=$sampleRate',
              'data': base64Encode(chunk),
            },
          },
        }),
      );
    } catch (e) {
      debugPrint('[GeminiLive] send fail: $e');
    }
  }

  @override
  void finalizeUtterance() {}

  @override
  Future<SttStreamEvent?> finish({
    Duration timeout = const Duration(seconds: 4),
  }) async {
    if (!_opened) return null;
    _flushChunks(force: true);
    _doneWait = Completer<SttStreamEvent>();
    try {
      _channel?.sink.add(
        jsonEncode({
          'realtimeInput': {'audioStreamEnd': true},
        }),
      );
    } catch (e) {
      debugPrint('[GeminiLive] audioStreamEnd fail: $e');
    }

    try {
      // Wait briefly for trailing inputTranscription frames before returning.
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
