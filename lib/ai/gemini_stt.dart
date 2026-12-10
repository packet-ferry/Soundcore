import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../audio/audio_duration.dart';
import '../audio/ogg_opus.dart';
import 'llm_client.dart';
import 'stt_types.dart';

class GeminiSttException implements Exception {
  const GeminiSttException(this.code, {this.detail});
  final String code;
  final String? detail;

  String get message => switch (code) {
    'credentials' => '请先配置 Gemini API Key',
    'audio' => '无法读取录音，请重新下载',
    'rate_limit' => 'Gemini 请求过于频繁，请稍后重试',
    'network' => '无法连接 Gemini，请检查网络后重试',
    'empty' => '未识别到语音，可重试',
    _ => 'Gemini 转写失败${detail == null ? '' : '（$detail）'}，请重试',
  };

  @override
  String toString() => 'GeminiSttException($code, $detail)';
}

/// File-based speech-to-text powered by Gemini 4 audio understanding.
class GeminiSttService {
  GeminiSttService({http.Client? client}) : _client = client ?? http.Client();

  static const _inlineMaxBytes = 15 * 1024 * 1024;
  static const _base = 'https://generativelanguage.googleapis.com/v1beta';
  static const _uploadBase =
      'https://generativelanguage.googleapis.com/upload/v1beta/files';

  final http.Client _client;
  String? apiKeyOverride;
  String? modelOverride;

  String? get apiKey {
    final override = apiKeyOverride?.trim();
    if (override != null && override.isNotEmpty) return override;
    final env = Platform.environment['GEMINI_API_KEY']?.trim();
    if (env != null && env.isNotEmpty) return env;
    return null;
  }

  String get effectiveModel {
    final m = modelOverride?.trim();
    return (m != null && m.isNotEmpty) ? m : LlmClient.defaultGeminiModel;
  }

  bool get isConfigured => apiKey != null;

  Future<SttResult> transcribePath(
    String path, {
    String? apiKeyValue,
    String? modelValue,
    String? language,
    SttFileProgressCallback? onProgress,
  }) async {
    final key = (apiKeyValue?.trim().isNotEmpty == true)
        ? apiKeyValue!.trim()
        : apiKey;
    if (key == null) throw const GeminiSttException('credentials');

    onProgress?.call(const SttFileProgress(SttFileStage.preparing));
    final playable = path.endsWith('.opus')
        ? await OggOpus.ensurePlayable(path)
        : path;
    final file = File(playable);
    if (!await file.exists() || await file.length() < 64) {
      throw const GeminiSttException('audio');
    }

    final bytes = await file.readAsBytes();
    final mimeType = playable.endsWith('.wav') ? 'audio/wav' : 'audio/ogg';
    final duration = await AudioDuration.read(playable);

    String? uploadedFileName;
    try {
      Map<String, dynamic> audioPart;
      if (bytes.length <= _inlineMaxBytes) {
        onProgress?.call(const SttFileProgress(SttFileStage.processing));
        audioPart = {
          'inline_data': {
            'mime_type': mimeType,
            'data': base64Encode(bytes),
          },
        };
      } else {
        onProgress?.call(
          SttFileProgress(
            SttFileStage.uploading,
            uploadedBytes: 0,
            totalBytes: bytes.length,
          ),
        );
        final uploaded = await _uploadFile(
          apiKey: key,
          bytes: bytes,
          mimeType: mimeType,
          displayName: playable.split('/').last,
        );
        uploadedFileName = uploaded.name;
        onProgress?.call(const SttFileProgress(SttFileStage.processing));
        audioPart = {
          'file_data': {'mime_type': mimeType, 'file_uri': uploaded.uri},
        };
      }

      final model = (modelValue?.trim().isNotEmpty == true)
          ? modelValue!.trim()
          : effectiveModel;
      final langHint = (language != null && language.isNotEmpty && language != 'auto')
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

      Future<http.Response> sendGenerate(String targetModel) {
        final uri = Uri.parse(
          '$_base/models/${Uri.encodeComponent(targetModel)}:generateContent',
        );
        return _client
            .post(
              uri,
              headers: {
                'Content-Type': 'application/json',
                'x-goog-api-key': key,
              },
              body: jsonEncode({
                'contents': [
                  {
                    'role': 'user',
                    'parts': [
                      audioPart,
                      {'text': prompt},
                    ],
                  },
                ],
                'generationConfig': {
                  'temperature': 0.1,
                  'responseMimeType': 'application/json',
                },
              }),
            )
            .timeout(const Duration(minutes: 5));
      }

      var res = await sendGenerate(model);
      if (res.statusCode == 404 && model != LlmClient.defaultGeminiModel) {
        res = await sendGenerate(LlmClient.defaultGeminiModel);
      }

      if (res.statusCode == 401 || res.statusCode == 403) {
        throw const GeminiSttException('credentials');
      }
      if (res.statusCode == 429) {
        throw const GeminiSttException('rate_limit');
      }
      if (res.statusCode < 200 || res.statusCode >= 300) {
        String? apiMsg;
        try {
          final errJson = jsonDecode(utf8.decode(res.bodyBytes));
          if (errJson is Map && errJson['error'] is Map) {
            apiMsg = errJson['error']['message']?.toString();
          }
        } catch (_) {}
        throw GeminiSttException(
          'response',
          detail: apiMsg != null && apiMsg.isNotEmpty
              ? 'HTTP ${res.statusCode}: $apiMsg'
              : 'HTTP ${res.statusCode}',
        );
      }

      onProgress?.call(const SttFileProgress(SttFileStage.fetching));
      final decoded = jsonDecode(utf8.decode(res.bodyBytes));
      final candidates = decoded is Map ? decoded['candidates'] : null;
      if (candidates is! List || candidates.isEmpty) {
        throw const GeminiSttException('empty');
      }
      final parts = candidates.first is Map && candidates.first['content'] is Map
          ? (candidates.first['content']['parts'] as List?)
          : null;
      final rawText = parts
          ?.whereType<Map>()
          .map((p) => '${p['text'] ?? ''}')
          .join()
          .trim();
      if (rawText == null || rawText.isEmpty) {
        throw const GeminiSttException('empty');
      }

      return parseResponse(
        rawText,
        sourcePath: path,
        durationSec: duration == null ? null : duration.inMilliseconds / 1000,
        fallbackLanguage: language,
      );
    } on GeminiSttException {
      rethrow;
    } on TimeoutException {
      throw const GeminiSttException('network', detail: '请求超时');
    } on SocketException catch (e) {
      throw GeminiSttException('network', detail: e.message);
    } on http.ClientException catch (e) {
      throw GeminiSttException('network', detail: e.message);
    } finally {
      if (uploadedFileName != null) {
        unawaited(_deleteFile(key, uploadedFileName));
      }
    }
  }

  @visibleForTesting
  static SttResult parseResponse(
    String rawText, {
    String? sourcePath,
    double? durationSec,
    String? fallbackLanguage,
  }) {
    var cleaned = rawText.trim();
    if (cleaned.startsWith('```')) {
      cleaned = cleaned
          .replaceFirst(RegExp(r'^```(?:json)?\s*', caseSensitive: false), '')
          .replaceFirst(RegExp(r'\s*```$'), '')
          .trim();
    }
    final decoded = jsonDecode(cleaned);
    if (decoded is! Map) throw const GeminiSttException('empty');

    final rawSegments = decoded['segments'] as List? ?? const [];
    final segments = <TranscriptSegment>[];
    for (var i = 0; i < rawSegments.length; i++) {
      final item = rawSegments[i];
      if (item is! Map) continue;
      final text = '${item['text'] ?? ''}'.trim();
      if (text.isEmpty) continue;
      final startMs = (item['startMs'] as num?)?.round() ?? 0;
      final endMs = (item['endMs'] as num?)?.round() ?? startMs;
      final speaker = item['speakerId']?.toString().trim();
      final lang = item['language']?.toString().trim();
      segments.add(
        TranscriptSegment(
          id: 'gem_${i}_$startMs',
          startMs: startMs < 0 ? 0 : startMs,
          endMs: endMs < startMs ? startMs : endMs,
          text: text,
          speakerId: speaker == null || speaker.isEmpty ? null : speaker,
          language: lang == null || lang.isEmpty ? null : lang,
        ),
      );
    }

    if (segments.isEmpty) throw const GeminiSttException('empty');
    final rendered = normalizeSttText(renderTranscriptFromSegments(segments));
    final lang = decoded['language']?.toString().trim();
    return SttResult(
      text: rendered,
      durationSec: durationSec,
      language: (lang != null && lang.isNotEmpty) ? lang : fallbackLanguage,
      sourcePath: sourcePath,
      segments: segments,
    );
  }

  Future<({String name, String uri})> _uploadFile({
    required String apiKey,
    required Uint8List bytes,
    required String mimeType,
    required String displayName,
  }) async {
    final startRes = await _client
        .post(
          Uri.parse(_uploadBase),
          headers: {
            'x-goog-api-key': apiKey,
            'X-Goog-Upload-Protocol': 'resumable',
            'X-Goog-Upload-Command': 'start',
            'X-Goog-Upload-Header-Content-Length': '${bytes.length}',
            'X-Goog-Upload-Header-Content-Type': mimeType,
            'Content-Type': 'application/json',
          },
          body: jsonEncode({
            'file': {'display_name': displayName},
          }),
        )
        .timeout(const Duration(seconds: 30));
    final uploadUrl = startRes.headers['x-goog-upload-url'];
    if (startRes.statusCode < 200 ||
        startRes.statusCode >= 300 ||
        uploadUrl == null) {
      throw GeminiSttException(
        'response',
        detail: 'Files start HTTP ${startRes.statusCode}',
      );
    }
    final putRes = await _client
        .post(
          Uri.parse(uploadUrl),
          headers: {
            'Content-Length': '${bytes.length}',
            'X-Goog-Upload-Offset': '0',
            'X-Goog-Upload-Command': 'upload, finalize',
          },
          body: bytes,
        )
        .timeout(const Duration(minutes: 3));
    if (putRes.statusCode < 200 || putRes.statusCode >= 300) {
      throw GeminiSttException(
        'response',
        detail: 'Files upload HTTP ${putRes.statusCode}',
      );
    }
    final json = jsonDecode(utf8.decode(putRes.bodyBytes)) as Map<String, dynamic>;
    final fileObj = json['file'] as Map<String, dynamic>?;
    final name = '${fileObj?['name'] ?? ''}';
    final uri = '${fileObj?['uri'] ?? ''}';
    if (name.isEmpty || uri.isEmpty) {
      throw const GeminiSttException('response', detail: 'missing file uri');
    }
    return (name: name, uri: uri);
  }

  Future<void> _deleteFile(String apiKey, String fileName) async {
    try {
      await _client
          .delete(
            Uri.parse('$_base/$fileName'),
            headers: {'x-goog-api-key': apiKey},
          )
          .timeout(const Duration(seconds: 15));
    } catch (e) {
      debugPrint('[GeminiSTT] cleanup $fileName: $e');
    }
  }

  void dispose() => _client.close();
}
