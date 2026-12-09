import 'dart:math' as math;

import 'llm_client.dart';
import 'meeting_summary.dart';
import 'stt_types.dart';

/// Input note entry for cross-recording search & Q&A.
class NoteSearchDocument {
  const NoteSearchDocument({
    required this.recordingKey,
    required this.title,
    required this.segments,
    this.summary,
    this.speakerAliases = const {},
  });

  final String recordingKey;
  final String title;
  final List<TranscriptSegment> segments;
  final MeetingSummary? summary;
  final Map<String, String> speakerAliases;
}

class RetrievedNoteChunk {
  const RetrievedNoteChunk({
    required this.recordingKey,
    required this.title,
    required this.startMs,
    required this.text,
    required this.score,
  });

  final String recordingKey;
  final String title;
  final int startMs;
  final String text;
  final double score;
}

/// High-level AI capabilities: structured meeting minutes, single-note Q&A,
/// and cross-note retrieval + Q&A.
class MeetingAiService {
  MeetingAiService({LlmClient? llm}) : _llm = llm ?? LlmClient();

  final LlmClient _llm;
  LlmClient get llm => _llm;

  static String _fmtMs(int ms) {
    final total = (ms / 1000).floor();
    final h = total ~/ 3600;
    final m = ((total % 3600) ~/ 60).toString().padLeft(2, '0');
    final s = (total % 60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }

  static String formatTranscriptForPrompt(
    List<TranscriptSegment> segments, {
    Map<String, String> aliases = const {},
  }) {
    final buf = StringBuffer();
    for (final seg in segments) {
      final speakerId = seg.speakerId?.trim();
      final speaker = speakerId != null && speakerId.isNotEmpty
          ? (aliases[speakerId]?.trim().isNotEmpty == true
                ? aliases[speakerId]!.trim()
                : '说话人 $speakerId')
          : null;
      final prefix = seg.hasTiming ? '[${_fmtMs(seg.startMs)}|${seg.startMs}ms] ' : '';
      if (speaker != null) {
        buf.writeln('$prefix$speaker: ${seg.text}');
      } else {
        buf.writeln('$prefix${seg.text}');
      }
    }
    return buf.toString().trim();
  }

  /// Generate structured conclusions, timestamped topic chapters, and To-Dos.
  Future<MeetingSummary> generateSummary({
    required String title,
    required List<TranscriptSegment> segments,
    Map<String, String> aliases = const {},
    int sourceRevision = 0,
  }) async {
    final formatted = formatTranscriptForPrompt(segments, aliases: aliases);
    if (formatted.isEmpty) throw const LlmException('empty');

    const systemPrompt = '''
你是一个专业的会议纪要与个人语音笔记助手。请根据带说话人和毫秒时间戳的录音逐字稿，提炼结构化 JSON。
必须严格输出合法 JSON，字段如下：
{
  "conclusions": ["核心结论1", "核心结论2"],
  "topics": [
    {"title": "话题标题", "startMs": 0, "endMs": 120000, "summary": "该段落核心内容摘要"}
  ],
  "actionItems": [
    {"id": "todo_1", "task": "具体行动项描述", "owner": "责任人姓名或null", "due": "截止时间或null", "done": false}
  ]
}
要求：
1. conclusions 提炼 2-5 条最重要的结论或共识，简洁有力。
2. topics 按时间顺序划分 2-6 个话题，startMs/endMs 必须使用原文中的真实毫秒时间戳（无时间戳则填 0）。
3. actionItems 仅提取明确提到的待办/跟进事项与对应责任人；如未提到责任人或时间，填 null。
4. 使用与原文一致的语言（中文为主时用中文）。''';

    final userPrompt = '录音标题：$title\n\n逐字稿：\n$formatted';
    final raw = await _llm.generateText(
      systemPrompt: systemPrompt,
      userPrompt: userPrompt,
      jsonMode: true,
    );
    final parsed = MeetingSummary.parseLlmResponse(
      raw,
      model: _llm.effectiveModel,
      sourceRevision: sourceRevision,
    );
    if (parsed == null || parsed.isEmpty) {
      throw const LlmException('empty');
    }
    return parsed;
  }

  /// Answer a natural-language question about a single recording.
  Future<AiQaMessage> askSingleRecording({
    required String recordingKey,
    required String title,
    required String question,
    required List<TranscriptSegment> segments,
    Map<String, String> aliases = const {},
    List<AiQaMessage> history = const [],
  }) async {
    final formatted = formatTranscriptForPrompt(segments, aliases: aliases);
    if (formatted.isEmpty) throw const LlmException('empty');

    const systemPrompt = '''
你是用户的个人语音笔记 AI 助手。请严格基于提供的录音逐字稿回答问题，不要编造原文未提及的事实。
如果引用某位发言人的观点，尽量标明说话人姓名和对应时间点（如 02:48）。回答简洁清晰。''';

    final historyBuf = StringBuffer();
    for (final turn in history.take(6)) {
      historyBuf.writeln('${turn.role == 'user' ? '用户' : '助手'}: ${turn.text}');
    }
    final userPrompt = '''
录音标题：$title
逐字稿：
$formatted

${historyBuf.isEmpty ? '' : '历史对话：\n$historyBuf\n'}用户提问：$question''';

    final answer = await _llm.generateText(
      systemPrompt: systemPrompt,
      userPrompt: userPrompt,
    );
    final topChunks = retrieveRelevantChunks(
      question: question,
      documents: [
        NoteSearchDocument(
          recordingKey: recordingKey,
          title: title,
          segments: segments,
          speakerAliases: aliases,
        ),
      ],
      topK: 2,
    );
    return AiQaMessage(
      role: 'assistant',
      text: answer,
      citations: [
        for (final c in topChunks)
          QaCitation(
            recordingKey: c.recordingKey,
            title: c.title,
            startMs: c.startMs,
            excerpt: c.text,
          ),
      ],
    );
  }

  /// Retrieve top-K relevant segments across multiple recordings and synthesize an answer.
  Future<AiQaMessage> askAcrossRecordings({
    required String question,
    required List<NoteSearchDocument> documents,
    List<AiQaMessage> history = const [],
  }) async {
    final chunks = retrieveRelevantChunks(
      question: question,
      documents: documents,
      topK: 8,
    );
    if (chunks.isEmpty) {
      return const AiQaMessage(
        role: 'assistant',
        text: '在现有录音笔记中未找到与该问题相关的内容。',
      );
    }

    final contextBuf = StringBuffer();
    for (var i = 0; i < chunks.length; i++) {
      final c = chunks[i];
      contextBuf.writeln(
        '[${i + 1}] 录音《${c.title}》(${_fmtMs(c.startMs)}): ${c.text}',
      );
    }

    const systemPrompt = '''
你是用户的个人跨笔记 AI 检索助手。请根据检索到的多篇录音片段回答用户问题。
要求：
1. 只依据提供的片段回答，不要臆测；如果片段信息不足，请如实说明。
2. 回答中明确指出信息来自哪篇录音（《标题》）以及大致时间点。''';

    final historyBuf = StringBuffer();
    for (final turn in history.take(6)) {
      historyBuf.writeln('${turn.role == 'user' ? '用户' : '助手'}: ${turn.text}');
    }

    final answer = await _llm.generateText(
      systemPrompt: systemPrompt,
      userPrompt:
          '相关录音片段：\n$contextBuf\n${historyBuf.isEmpty ? '' : '历史对话：\n$historyBuf\n'}用户提问：$question',
    );

    final seenKeys = <String>{};
    final citations = <QaCitation>[];
    for (final c in chunks) {
      final dedup = '${c.recordingKey}:${c.startMs}';
      if (!seenKeys.add(dedup)) continue;
      citations.add(
        QaCitation(
          recordingKey: c.recordingKey,
          title: c.title,
          startMs: c.startMs,
          excerpt: c.text,
        ),
      );
      if (citations.length >= 4) break;
    }

    return AiQaMessage(role: 'assistant', text: answer, citations: citations);
  }

  /// Pure-Dart local retrieval scoring (handles Chinese bigrams + English words).
  static List<RetrievedNoteChunk> retrieveRelevantChunks({
    required String question,
    required List<NoteSearchDocument> documents,
    int topK = 8,
  }) {
    final queryTokens = _tokenize(question);
    if (queryTokens.isEmpty) return const [];

    final candidates = <RetrievedNoteChunk>[];
    for (final doc in documents) {
      // Score summary conclusions if present.
      final summaryText = doc.summary?.conclusions.join('；') ?? '';
      if (summaryText.isNotEmpty) {
        final score = _scoreText('${doc.title} $summaryText', queryTokens);
        if (score > 0) {
          candidates.add(
            RetrievedNoteChunk(
              recordingKey: doc.recordingKey,
              title: doc.title,
              startMs: 0,
              text: '核心结论：$summaryText',
              score: score * 1.15,
            ),
          );
        }
      }

      for (final seg in doc.segments) {
        final speakerId = seg.speakerId?.trim();
        final speakerName = speakerId != null && speakerId.isNotEmpty
            ? (doc.speakerAliases[speakerId]?.trim().isNotEmpty == true
                  ? doc.speakerAliases[speakerId]!.trim()
                  : '说话人 $speakerId')
            : '';
        final line = speakerName.isEmpty ? seg.text : '$speakerName: ${seg.text}';
        final score = _scoreText('${doc.title} $line', queryTokens);
        if (score > 0) {
          candidates.add(
            RetrievedNoteChunk(
              recordingKey: doc.recordingKey,
              title: doc.title,
              startMs: seg.startMs,
              text: line,
              score: score,
            ),
          );
        }
      }
    }

    candidates.sort((a, b) => b.score.compareTo(a.score));
    if (candidates.length <= topK) return candidates;
    return candidates.sublist(0, topK);
  }

  static Set<String> _tokenize(String input) {
    final lower = input.toLowerCase().trim();
    if (lower.isEmpty) return const {};
    final tokens = <String>{};
    // ASCII words / numbers
    for (final m in RegExp(r'[a-z0-9]{2,}').allMatches(lower)) {
      tokens.add(m.group(0)!);
    }
    // CJK characters & bigrams
    final cjkRuns = RegExp(r'[\u4e00-\u9fff]+').allMatches(lower);
    for (final m in cjkRuns) {
      final run = m.group(0)!;
      if (run.length == 1) {
        tokens.add(run);
      } else {
        for (var i = 0; i < run.length - 1; i++) {
          tokens.add(run.substring(i, i + 2));
        }
      }
    }
    return tokens;
  }

  static double _scoreText(String text, Set<String> queryTokens) {
    final lower = text.toLowerCase();
    var hits = 0;
    for (final token in queryTokens) {
      if (lower.contains(token)) hits++;
    }
    if (hits == 0) return 0;
    // Normalize mildly by query coverage & text length.
    return hits / math.sqrt(queryTokens.length * (1 + lower.length / 80));
  }
}
