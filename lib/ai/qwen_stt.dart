import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../audio/audio_duration.dart';
import '../audio/ogg_opus.dart';
import 'gemini_stt.dart';
import 'stt_types.dart';

class QwenSttException implements Exception {
  const QwenSttException(this.code, {this.detail});
  final String code;
  final String? detail;

  String get message => switch (code) {
    'credentials' => '请先配置阿里云百炼 DashScope API Key',
    'audio' => '无法读取录音，请重新下载',
    'rate_limit' => 'Qwen 请求过于频繁，请稍后重试',
    'network' =>
      '无法连接阿里云百炼服务${detail == null ? '' : '（$detail）'}，请检查网络后重试',
    'empty' => '未识别到语音，可重试',
    _ => 'Qwen 转写失败${detail == null ? '' : '（$detail）'}，请重试',
  };

  @override
  String toString() => 'QwenSttException($code, $detail)';
}

/// File-based speech-to-text powered by Qwen3.8-Omni-Flash via DashScope
/// OpenAI-compatible Chat Completions API.
class QwenSttService {
  QwenSttService({http.Client? client}) : _client = client ?? http.Client();

  static const defaultBaseUrl = 'https://dashscope.aliyuncs.com/compatible-mode/v1';
  static const defaultModel = 'qwen3.8-omni-flash';
  // 45 seconds of 160-byte Opus frames (20 ms/frame) keeps base64 payloads
  // well below DashScope's chat/completions gateway limit.
  static const _chunkFrames = 2250;
  static const _chunkRawBytes = _chunkFrames * OggOpus.frameSize;
  static const _chunkDurationMs = _chunkFrames * 20;

  final http.Client _client;
  String? apiKeyOverride;

  String? get apiKey {
    final override = apiKeyOverride?.trim();
    if (override != null && override.isNotEmpty) return override;
    final env = Platform.environment['DASHSCOPE_API_KEY']?.trim();
    if (env != null && env.isNotEmpty) return env;
    return null;
  }

  bool get isConfigured => apiKey != null;

  Future<SttResult> transcribePath(
    String path, {
    String? apiKeyValue,
    String? language,
    SttFileProgressCallback? onProgress,
  }) async {
    final key = (apiKeyValue?.trim().isNotEmpty == true)
        ? apiKeyValue!.trim()
        : apiKey;
    if (key == null) throw const QwenSttException('credentials');

    onProgress?.call(const SttFileProgress(SttFileStage.preparing));
    final sourceFile = File(path);
    if (!await sourceFile.exists() || await sourceFile.length() < 64) {
      throw const QwenSttException('audio');
    }

    if (path.toLowerCase().endsWith('.opus')) {
      final rawBytes = await sourceFile.readAsBytes();
      if (!OggOpus.isOgg(rawBytes) &&
          !OggOpus.isWav(rawBytes) &&
          rawBytes.length > _chunkRawBytes) {
        return _transcribeChunkedOpus(
          rawBytes,
          key: key,
          sourcePath: path,
          language: language,
          onProgress: onProgress,
        );
      }
    }

    final playable = path.toLowerCase().endsWith('.opus')
        ? await OggOpus.ensurePlayable(path)
        : path;
    final file = File(playable);
    if (!await file.exists() || await file.length() < 64) {
      throw const QwenSttException('audio');
    }

    final bytes = await file.readAsBytes();
    final lower = playable.toLowerCase();
    final String format;
    final String mimeType;
    if (lower.endsWith('.mp3')) {
      format = 'mp3';
      mimeType = 'audio/mp3';
    } else if (lower.endsWith('.ogg') || lower.endsWith('.opus')) {
      format = 'ogg';
      mimeType = 'audio/ogg';
    } else {
      format = 'wav';
      mimeType = 'audio/wav';
    }

    final duration = await AudioDuration.read(playable);
    onProgress?.call(const SttFileProgress(SttFileStage.processing));
    final result = await _transcribeBytes(
      bytes,
      key: key,
      format: format,
      mimeType: mimeType,
      sourcePath: path,
      durationSec: duration == null ? null : duration.inMilliseconds / 1000,
      language: language,
      onProgress: onProgress,
    );
    return result;
  }

  Future<SttResult> _transcribeChunkedOpus(
    Uint8List rawBytes, {
    required String key,
    required String sourcePath,
    String? language,
    SttFileProgressCallback? onProgress,
  }) async {
    final totalDurationSec = (rawBytes.length / OggOpus.frameSize) * 0.02;
    final allSegments = <TranscriptSegment>[];
    final fallbackTexts = <String>[];
    String? detectedLanguage;

    var offset = 0;
    var chunkIndex = 0;
    while (offset < rawBytes.length) {
      final end = (offset + _chunkRawBytes <= rawBytes.length)
          ? offset + _chunkRawBytes
          : rawBytes.length;
      final slice = Uint8List.sublistView(rawBytes, offset, end);
      final oggBytes = OggOpus.muxRawFrames(slice);
      final chunkOffsetMs = chunkIndex * _chunkDurationMs;

      onProgress?.call(
        SttFileProgress(
          SttFileStage.uploading,
          uploadedBytes: offset,
          totalBytes: rawBytes.length,
        ),
      );

      try {
        final chunkResult = await _transcribeBytes(
          oggBytes,
          key: key,
          format: 'ogg',
          mimeType: 'audio/ogg',
          sourcePath: sourcePath,
          durationSec: (slice.length / OggOpus.frameSize) * 0.02,
          language: language,
        );
        detectedLanguage ??= chunkResult.language;
        if (chunkResult.segments.isNotEmpty) {
          for (final seg in chunkResult.segments) {
            allSegments.add(
              TranscriptSegment(
                id: 'c${chunkIndex}_${seg.id}',
                startMs: seg.startMs + chunkOffsetMs,
                endMs: seg.endMs + chunkOffsetMs,
                text: seg.text,
                speakerId: seg.speakerId,
                language: seg.language,
              ),
            );
          }
        } else if (chunkResult.text.trim().isNotEmpty) {
          fallbackTexts.add(chunkResult.text.trim());
        }
      } on QwenSttException catch (e) {
        if (e.code != 'empty') rethrow;
      }

      offset = end;
      chunkIndex++;
    }

    onProgress?.call(const SttFileProgress(SttFileStage.fetching));
    if (allSegments.isEmpty && fallbackTexts.isEmpty) {
      throw const QwenSttException('empty');
    }

    final mergedText = allSegments.isNotEmpty
        ? renderTranscriptFromSegments(allSegments)
        : fallbackTexts.join('\n');

    return SttResult(
      text: mergedText,
      durationSec: totalDurationSec,
      language: detectedLanguage ?? language,
      sourcePath: sourcePath,
      segments: allSegments,
    );
  }

  Future<SttResult> _transcribeBytes(
    Uint8List bytes, {
    required String key,
    required String format,
    required String mimeType,
    required String sourcePath,
    double? durationSec,
    String? language,
    SttFileProgressCallback? onProgress,
  }) async {

    final langHint =
        (language != null && language.isNotEmpty && language != 'auto')
        ? '主要语言提示：$language。'
        : '自动识别语种（支持中英混合及多语言）。';

    final prompt = '''
请将这段音频精确转写为带说话人分离与毫秒时间戳的逐字稿。$langHint
严格输出合法 JSON（不要包含 markdown 代码块），格式如下：
{
  "language": "zh",
  "segments": [
    {
      "speakerId": "1",
      "startMs": 0,
      "endMs": 3200,
      "text": "完整句子文本",
      "language": "zh"
    }
  ]
}
要求：
1. 尽量准确区分不同发言人（"1", "2", "3"...）。
2. startMs 与 endMs 必须是对应语句在音频中的真实毫秒起止时间。
3. 保留完整原意并加上自然标点；如果完全无人声，segments 返回空数组 []。''';

    try {
      final uri = Uri.parse('$defaultBaseUrl/chat/completions');
      final body = jsonEncode({
        'model': defaultModel,
        'temperature': 0.1,
        'messages': [
          {
            'role': 'user',
            'content': [
              {
                'type': 'input_audio',
                'input_audio': {
                  'data': 'data:$mimeType;base64,${base64Encode(bytes)}',
                  'format': format,
                },
              },
              {'type': 'text', 'text': prompt},
            ],
          },
        ],
      });
      final headers = {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $key',
        'Connection': 'close',
      };

      late final http.Response res;
      const maxAttempts = 3;
      for (var attempt = 1; ; attempt++) {
        try {
          res = await _client
              .post(uri, headers: headers, body: body)
              .timeout(const Duration(minutes: 5));
          break;
        } on TimeoutException {
          if (attempt >= maxAttempts) rethrow;
        } on SocketException {
          if (attempt >= maxAttempts) rethrow;
        } on http.ClientException {
          if (attempt >= maxAttempts) rethrow;
        }
        await Future<void>.delayed(Duration(milliseconds: 600 * attempt));
      }

      if (res.statusCode == 401 || res.statusCode == 403) {
        throw const QwenSttException('credentials');
      }
      if (res.statusCode == 429) {
        throw const QwenSttException('rate_limit');
      }
      if (res.statusCode < 200 || res.statusCode >= 300) {
        String? apiMsg;
        try {
          final errJson = jsonDecode(utf8.decode(res.bodyBytes));
          if (errJson is Map && errJson['error'] is Map) {
            apiMsg = errJson['error']['message']?.toString();
          }
        } catch (_) {}
        throw QwenSttException(
          'response',
          detail: apiMsg != null && apiMsg.isNotEmpty
              ? 'HTTP ${res.statusCode}: $apiMsg'
              : 'HTTP ${res.statusCode}',
        );
      }

      onProgress?.call(const SttFileProgress(SttFileStage.fetching));
      final decoded = jsonDecode(utf8.decode(res.bodyBytes));
      final choices = decoded is Map ? decoded['choices'] : null;
      if (choices is! List || choices.isEmpty) {
        throw const QwenSttException('empty');
      }
      final message = choices.first is Map ? choices.first['message'] : null;
      final content = message is Map ? message['content'] : null;
      final String rawText;
      if (content is String) {
        rawText = content.trim();
      } else if (content is List) {
        rawText = content
            .whereType<Map>()
            .map((p) => '${p['text'] ?? ''}')
            .join()
            .trim();
      } else {
        rawText = '';
      }
      if (rawText.isEmpty) {
        throw const QwenSttException('empty');
      }

      return parseResponse(
        rawText,
        sourcePath: sourcePath,
        durationSec: durationSec,
        fallbackLanguage: language,
      );
    } on QwenSttException {
      rethrow;
    } on TimeoutException {
      throw const QwenSttException('network', detail: '请求超时');
    } on SocketException catch (e) {
      throw QwenSttException('network', detail: e.message);
    } on http.ClientException catch (e) {
      throw QwenSttException('network', detail: e.message);
    }
  }

  @visibleForTesting
  static SttResult parseResponse(
    String rawText, {
    String? sourcePath,
    double? durationSec,
    String? fallbackLanguage,
  }) {
    try {
      return GeminiSttService.parseResponse(
        rawText,
        sourcePath: sourcePath,
        durationSec: durationSec,
        fallbackLanguage: fallbackLanguage,
      );
    } on GeminiSttException catch (e) {
      throw QwenSttException(e.code, detail: e.detail);
    }
  }

  void dispose() => _client.close();
}
