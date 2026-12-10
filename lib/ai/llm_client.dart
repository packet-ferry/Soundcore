import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

enum LlmProviderKind {
  gemini('Gemini'),
  openAiCompatible('OpenAI 兼容');

  const LlmProviderKind(this.label);
  final String label;

  static LlmProviderKind parse(Object? value) {
    for (final kind in values) {
      if (kind.name == value) return kind;
    }
    return LlmProviderKind.gemini;
  }
}

class LlmException implements Exception {
  const LlmException(this.code, {this.detail});

  final String code;
  final String? detail;

  String get message => switch (code) {
    'credentials' => '请先在设置中填写 Gemini / AI API Key',
    'rate_limit' => 'AI 请求过于频繁，请稍后重试',
    'network' => '无法连接 AI 服务，请检查网络',
    'empty' => 'AI 未返回有效内容，请重试',
    _ => 'AI 处理失败${detail == null ? '' : '（$detail）'}',
  };

  @override
  String toString() => 'LlmException($code, $detail)';
}

/// Lightweight LLM client defaulting to Gemini REST API, with OpenAI-compatible support.
class LlmClient {
  LlmClient({http.Client? client}) : _client = client ?? http.Client();

  static const defaultGeminiModel = 'gemini-3.5-flash-lite';
  static const defaultOpenAiBaseUrl = 'https://api.openai.com/v1';
  static const defaultOpenAiModel = 'gpt-4o-mini';

  final http.Client _client;

  LlmProviderKind providerKind = LlmProviderKind.gemini;
  String? apiKeyOverride;
  String? baseUrlOverride;
  String? modelOverride;

  String? get apiKey {
    final override = apiKeyOverride?.trim();
    if (override != null && override.isNotEmpty) return override;
    final envKey = providerKind == LlmProviderKind.gemini
        ? Platform.environment['GEMINI_API_KEY']?.trim()
        : Platform.environment['OPENAI_API_KEY']?.trim();
    if (envKey != null && envKey.isNotEmpty) return envKey;
    return null;
  }

  String get effectiveModel {
    final m = modelOverride?.trim();
    if (m != null && m.isNotEmpty) return m;
    return providerKind == LlmProviderKind.gemini
        ? defaultGeminiModel
        : defaultOpenAiModel;
  }

  bool get isConfigured => apiKey != null;

  Future<String> generateText({
    required String systemPrompt,
    required String userPrompt,
    bool jsonMode = false,
    Duration timeout = const Duration(seconds: 90),
  }) async {
    final key = apiKey;
    if (key == null) throw const LlmException('credentials');

    try {
      if (providerKind == LlmProviderKind.gemini) {
        return await _callGemini(
          apiKey: key,
          model: effectiveModel,
          systemPrompt: systemPrompt,
          userPrompt: userPrompt,
          jsonMode: jsonMode,
          timeout: timeout,
        );
      }
      return await _callOpenAiCompatible(
        apiKey: key,
        baseUrl: _effectiveOpenAiBaseUrl(),
        model: effectiveModel,
        systemPrompt: systemPrompt,
        userPrompt: userPrompt,
        jsonMode: jsonMode,
        timeout: timeout,
      );
    } on LlmException {
      rethrow;
    } on TimeoutException {
      throw const LlmException('network', detail: '请求超时');
    } on SocketException catch (e) {
      throw LlmException('network', detail: e.message);
    } on http.ClientException catch (e) {
      throw LlmException('network', detail: e.message);
    }
  }

  String _effectiveOpenAiBaseUrl() {
    final raw = baseUrlOverride?.trim();
    if (raw == null || raw.isEmpty) return defaultOpenAiBaseUrl;
    return raw.endsWith('/') ? raw.substring(0, raw.length - 1) : raw;
  }

  Future<String> _callGemini({
    required String apiKey,
    required String model,
    required String systemPrompt,
    required String userPrompt,
    required bool jsonMode,
    required Duration timeout,
  }) async {
    final customBase = baseUrlOverride?.trim();
    final root = (customBase != null && customBase.isNotEmpty)
        ? (customBase.endsWith('/')
              ? customBase.substring(0, customBase.length - 1)
              : customBase)
        : 'https://generativelanguage.googleapis.com/v1beta';
    final body = <String, dynamic>{
      'systemInstruction': {
        'parts': [
          {'text': systemPrompt},
        ],
      },
      'contents': [
        {
          'role': 'user',
          'parts': [
            {'text': userPrompt},
          ],
        },
      ],
      'generationConfig': {
        'temperature': jsonMode ? 0.2 : 0.4,
        if (jsonMode) 'responseMimeType': 'application/json',
      },
    };
    Future<http.Response> sendGemini(String targetModel) {
      final uri = Uri.parse(
        '$root/models/${Uri.encodeComponent(targetModel)}:generateContent',
      );
      return _client
          .post(
            uri,
            headers: {
              'Content-Type': 'application/json',
              'x-goog-api-key': apiKey,
            },
            body: jsonEncode(body),
          )
          .timeout(timeout);
    }

    var res = await sendGemini(model);
    if (res.statusCode == 404 && model != defaultGeminiModel) {
      res = await sendGemini(defaultGeminiModel);
    }
    _checkHttp(res.statusCode, res.body);
    final decoded = jsonDecode(utf8.decode(res.bodyBytes));
    final candidates = decoded is Map ? decoded['candidates'] : null;
    if (candidates is! List || candidates.isEmpty) {
      throw const LlmException('empty');
    }
    final first = candidates.first;
    final parts = first is Map && first['content'] is Map
        ? (first['content']['parts'] as List?)
        : null;
    final text = parts
        ?.whereType<Map>()
        .map((p) => '${p['text'] ?? ''}')
        .join()
        .trim();
    if (text == null || text.isEmpty) throw const LlmException('empty');
    return text;
  }

  Future<String> _callOpenAiCompatible({
    required String apiKey,
    required String baseUrl,
    required String model,
    required String systemPrompt,
    required String userPrompt,
    required bool jsonMode,
    required Duration timeout,
  }) async {
    final uri = Uri.parse('$baseUrl/chat/completions');
    final body = <String, dynamic>{
      'model': model,
      'temperature': jsonMode ? 0.2 : 0.4,
      if (jsonMode) 'response_format': {'type': 'json_object'},
      'messages': [
        {'role': 'system', 'content': systemPrompt},
        {'role': 'user', 'content': userPrompt},
      ],
    };
    final res = await _client
        .post(
          uri,
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $apiKey',
          },
          body: jsonEncode(body),
        )
        .timeout(timeout);
    _checkHttp(res.statusCode, res.body);
    final decoded = jsonDecode(utf8.decode(res.bodyBytes));
    final choices = decoded is Map ? decoded['choices'] : null;
    if (choices is! List || choices.isEmpty) {
      throw const LlmException('empty');
    }
    final message = choices.first is Map ? choices.first['message'] : null;
    final text = message is Map ? '${message['content'] ?? ''}'.trim() : '';
    if (text.isEmpty) throw const LlmException('empty');
    return text;
  }

  static void _checkHttp(int statusCode, String body) {
    if (statusCode >= 200 && statusCode < 300) return;
    if (statusCode == 401 || statusCode == 403) {
      throw const LlmException('credentials');
    }
    if (statusCode == 429) {
      throw const LlmException('rate_limit');
    }
    throw LlmException('response', detail: 'HTTP $statusCode');
  }

  void dispose() => _client.close();
}
