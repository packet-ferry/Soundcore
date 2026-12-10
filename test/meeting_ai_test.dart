import 'dart:convert';
import 'dart:io';

import 'package:anker_recorder/ai/gemini_live_stt_stream.dart';
import 'package:anker_recorder/ai/gemini_stt.dart';
import 'package:anker_recorder/ai/qwen_live_stt_stream.dart';
import 'package:anker_recorder/ai/qwen_stt.dart';
import 'package:anker_recorder/ai/llm_client.dart';
import 'package:anker_recorder/ai/meeting_ai_service.dart';
import 'package:anker_recorder/ai/meeting_summary.dart';
import 'package:anker_recorder/ai/speech_provider.dart';
import 'package:anker_recorder/ai/stt_types.dart';
import 'package:anker_recorder/state/app_settings_store.dart';
import 'package:anker_recorder/state/meeting_summary_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('MeetingSummary.parseLlmResponse strips markdown fences and parses fields', () {
    const raw = '''```json
{
  "conclusions": ["Q4预算锁定120万", "海外推广占比40%"],
  "topics": [
    {"title": "预算分配", "startMs": 12000, "endMs": 65000, "summary": "对齐研发与推广预算"}
  ],
  "actionItems": [
    {"id": "todo_1", "task": "输出预算拆解表", "owner": "李敏", "due": "周五", "done": false}
  ]
}
```''';

    final summary = MeetingSummary.parseLlmResponse(
      raw,
      model: 'gemini-2.5-flash',
      sourceRevision: 2,
    );
    expect(summary, isNotNull);
    expect(summary!.conclusions, hasLength(2));
    expect(summary.topics.single.startMs, 12000);
    expect(summary.actionItems.single.owner, '李敏');
    expect(summary.model, 'gemini-2.5-flash');
    expect(summary.sourceRevision, 2);
  });

  test('MeetingSummaryStore encodes and decodes summaries', () {
    final original = {
      'file:123': const MeetingSummary(
        conclusions: ['结论一'],
        topics: [
          MeetingTopic(
            title: '开场',
            startMs: 0,
            endMs: 30000,
            summary: '背景介绍',
          ),
        ],
        actionItems: [
          MeetingActionItem(
            id: 'a1',
            task: '发送纪要',
            owner: '张伟',
            done: true,
          ),
        ],
        generatedAtMs: 1700000000000,
        model: 'gemini-2.5-flash',
      ),
    };
    final decoded = MeetingSummaryStore.decode(
      MeetingSummaryStore.encode(original),
    );
    expect(decoded.keys, contains('file:123'));
    expect(decoded['file:123']!.actionItems.single.done, isTrue);
    expect(decoded['file:123']!.topics.single.endMs, 30000);
  });

  test('LlmClient calls Gemini generateContent with x-goog-api-key', () async {
    late Uri capturedUri;
    late Map<String, String> capturedHeaders;
    late Map<String, dynamic> capturedBody;

    final client = MockClient((req) async {
      capturedUri = req.url;
      capturedHeaders = req.headers;
      capturedBody = jsonDecode(req.body) as Map<String, dynamic>;
      return http.Response(
        jsonEncode({
          'candidates': [
            {
              'content': {
                'parts': [
                  {'text': '{"conclusions":["ok"],"topics":[],"actionItems":[]}'},
                ],
              },
            },
          ],
        }),
        200,
        headers: {'content-type': 'application/json'},
      );
    });

    final llm = LlmClient(client: client)..apiKeyOverride = 'test-gemini-key';
    final text = await llm.generateText(
      systemPrompt: 'sys',
      userPrompt: 'usr',
      jsonMode: true,
    );

    expect(capturedUri.toString(), contains('gemini-3.5-flash-lite:generateContent'));
    expect(capturedHeaders['x-goog-api-key'], 'test-gemini-key');
    expect(
      (capturedBody['generationConfig'] as Map)['responseMimeType'],
      'application/json',
    );
    expect(text, contains('"conclusions"'));
  });

  test('MeetingAiService retrieves relevant Chinese & English chunks across notes', () {
    const docs = [
      NoteSearchDocument(
        recordingKey: 'file:1',
        title: 'Q4预算评审会',
        segments: [
          TranscriptSegment(
            id: 's1',
            startMs: 45000,
            endMs: 52000,
            text: '财务建议总预算控制在120万以内',
            speakerId: '2',
          ),
        ],
        speakerAliases: {'2': '李敏'},
      ),
      NoteSearchDocument(
        recordingKey: 'file:2',
        title: '产品设计周会',
        segments: [
          TranscriptSegment(
            id: 's2',
            startMs: 10000,
            endMs: 18000,
            text: '下周完成蓝牙配对页面重构',
            speakerId: '1',
          ),
        ],
      ),
    ];

    final chunks = MeetingAiService.retrieveRelevantChunks(
      question: '李敏对预算提了什么意见',
      documents: docs,
      topK: 3,
    );
    expect(chunks, isNotEmpty);
    expect(chunks.first.recordingKey, 'file:1');
    expect(chunks.first.startMs, 45000);
    expect(chunks.first.text, contains('李敏'));
  });

  test('AppSettings persists Gemini LLM configuration', () {
    const settings = AppSettings(
      llmProvider: LlmProviderKind.gemini,
      llmApiKey: 'AIzaTest',
      llmModel: 'gemini-2.5-pro',
      autoGenerateSummary: false,
    );
    final decoded = AppSettings.fromJson(settings.toJson());
    expect(decoded.llmProvider, LlmProviderKind.gemini);
    expect(decoded.llmApiKey, 'AIzaTest');
    expect(decoded.llmModel, 'gemini-2.5-pro');
    expect(decoded.autoGenerateSummary, isFalse);
  });

  test('GeminiSttService.parseResponse extracts diarized segments and timestamps', () {
    const raw = '''```json
{
  "language": "zh",
  "segments": [
    {"speakerId": "1", "startMs": 500, "endMs": 2200, "text": "大家好", "language": "zh"},
    {"speakerId": "2", "startMs": 2500, "endMs": 4100, "text": "Hello", "language": "en"}
  ]
}
```''';
    final result = GeminiSttService.parseResponse(raw, sourcePath: '/tmp/a.ogg');
    expect(result.language, 'zh');
    expect(result.segments, hasLength(2));
    expect(result.segments[0].speakerId, '1');
    expect(result.segments[0].startMs, 500);
    expect(result.segments[1].language, 'en');
    expect(result.text, contains('说话人 1：大家好'));
    expect(result.text, contains('说话人 2：Hello'));
  });

  test('GeminiLiveSttStreamSession builds valid BidiGenerateContent setup payload', () {
    final session = GeminiLiveSttStreamSession(apiKey: 'AIzaTest');
    final setup = session.setupPayloadForTesting['setup'] as Map<String, dynamic>;
    expect(setup['model'], 'models/gemini-3.5-transcribe-live');
    expect(setup['inputAudioTranscription'], isA<Map>());
    expect(
      (setup['generationConfig'] as Map)['responseModalities'],
      ['AUDIO'],
    );
    expect(
      initialSpeechProvider(
        saved: null,
        appleSupported: true,
        sonioxConfigured: false,
        geminiConfigured: true,
      ),
      SttProvider.gemini,
    );
    expect(SttProvider.gemini.fileOnly, isFalse);
  });

  test('QwenSttService & QwenOmniLiveSttStreamSession configuration and parsing', () {
    expect(SttProvider.qwen.fileOnly, isFalse);
    expect(SttProvider.parse('qwen'), SttProvider.qwen);

    const settings = AppSettings(
      speechProvider: SttProvider.qwen,
      qwenApiKey: 'sk-dashscope-test',
    );
    final decoded = AppSettings.fromJson(settings.toJson());
    expect(decoded.speechProvider, SttProvider.qwen);
    expect(decoded.qwenApiKey, 'sk-dashscope-test');

    final live = QwenOmniLiveSttStreamSession(apiKey: 'sk-dashscope-test');
    final update = live.sessionUpdatePayloadForTesting;
    expect(update['type'], 'session.update');
    final session = update['session'] as Map<String, dynamic>;
    expect(session['input_audio_format'], 'pcm16');
    expect(
      (session['input_audio_transcription'] as Map)['model'],
      'qwen3-asr-flash-realtime',
    );

    const raw = '''{
      "language": "zh",
      "segments": [
        {"speakerId": "1", "startMs": 0, "endMs": 1800, "text": "开始开会", "language": "zh"}
      ]
    }''';
    final result = QwenSttService.parseResponse(raw, sourcePath: '/tmp/a.wav');
    expect(result.segments, hasLength(1));
    expect(result.text, contains('说话人 1：开始开会'));
  });

  test('QwenSttService retries on Connection reset by peer and sets Connection: close', () async {
    final tempDir = await Directory.systemTemp.createTemp('qwen_retry_test');
    final wavFile = File('${tempDir.path}/sample.wav');
    await wavFile.writeAsBytes(List<int>.filled(128, 1));
    addTearDown(() => tempDir.delete(recursive: true));

    var attempts = 0;
    final mockClient = MockClient((request) async {
      attempts++;
      expect(request.headers['Connection'], 'close');
      if (attempts < 2) {
        throw const SocketException('Connection reset by peer');
      }
      return http.Response.bytes(
        utf8.encode(
          jsonEncode({
            'choices': [
              {
                'message': {
                  'content': jsonEncode({
                    'language': 'zh',
                    'segments': [
                      {
                        'speakerId': '1',
                        'startMs': 0,
                        'endMs': 1200,
                        'text': '测试重试成功',
                        'language': 'zh',
                      },
                    ],
                  }),
                },
              },
            ],
          }),
        ),
        200,
      );
    });

    final service = QwenSttService(client: mockClient);
    final result = await service.transcribePath(
      wavFile.path,
      apiKeyValue: 'sk-dashscope-test',
    );
    expect(attempts, 2);
    expect(result.text, contains('测试重试成功'));
  });

  test('QwenSttService splits long raw opus files into 45s chunks and offsets timestamps', () async {
    final tempDir = await Directory.systemTemp.createTemp('qwen_chunk_test');
    final opusFile = File('${tempDir.path}/long.opus');
    // 2300 frames * 160 bytes = 368,000 bytes (46s -> 2 chunks: 45s + 1s).
    await opusFile.writeAsBytes(List<int>.filled(2300 * 160, 0x11));
    addTearDown(() => tempDir.delete(recursive: true));

    var chunkCall = 0;
    final mockClient = MockClient((request) async {
      chunkCall++;
      final text = chunkCall == 1 ? '第一段' : '第二段';
      return http.Response.bytes(
        utf8.encode(
          jsonEncode({
            'choices': [
              {
                'message': {
                  'content': jsonEncode({
                    'language': 'zh',
                    'segments': [
                      {
                        'speakerId': '1',
                        'startMs': 100,
                        'endMs': 900,
                        'text': text,
                        'language': 'zh',
                      },
                    ],
                  }),
                },
              },
            ],
          }),
        ),
        200,
      );
    });

    final service = QwenSttService(client: mockClient);
    final result = await service.transcribePath(
      opusFile.path,
      apiKeyValue: 'sk-dashscope-test',
    );
    expect(chunkCall, 2);
    expect(result.segments, hasLength(2));
    expect(result.segments[0].startMs, 100);
    expect(result.segments[1].startMs, 45100);
    expect(result.segments[1].endMs, 45900);
    expect(result.text, contains('第一段'));
    expect(result.text, contains('第二段'));
  });
}
