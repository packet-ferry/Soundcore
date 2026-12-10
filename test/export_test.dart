import 'dart:convert';
import 'dart:typed_data';

import 'package:anker_recorder/ai/meeting_summary.dart';
import 'package:anker_recorder/ai/stt_types.dart';
import 'package:anker_recorder/export/audio_exporter.dart';
import 'package:anker_recorder/export/document_exporter.dart';
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/widgets.dart' as pw;

void main() {
  const segments = [
    TranscriptSegment(
      id: '1',
      startMs: 1000,
      endMs: 2500,
      text: '预算上限控制在120万',
      speakerId: '1',
      language: 'zh',
    ),
    TranscriptSegment(
      id: '2',
      startMs: 3000,
      endMs: 5000,
      text: 'Agreed on the Q4 budget.',
      speakerId: '2',
      language: 'en',
    ),
  ];

  const summary = MeetingSummary(
    conclusions: ['Q4预算锁定120万'],
    topics: [
      MeetingTopic(
        title: '预算评审',
        startMs: 1000,
        endMs: 5000,
        summary: '明确Q4预算上限',
      ),
    ],
    actionItems: [
      MeetingActionItem(
        id: 'todo_1',
        task: '输出预算拆解表',
        owner: '李敏',
        due: '周五',
        done: false,
      ),
    ],
    generatedAtMs: 1700000000000,
  );

  test('buildMarkdown formats summary, To-Dos, aliases, and timestamps', () {
    final md = DocumentExporter.buildMarkdown(
      title: 'Q4预算会',
      segments: segments,
      summary: summary,
      speakerAliases: const {'1': '张伟', '2': 'Alex'},
    );
    expect(md, contains('# Q4预算会'));
    expect(md, contains('## 核心结论'));
    expect(md, contains('- [ ] 输出预算拆解表（责任人: 李敏 · 周五）'));
    expect(md, contains('`[00:01]` **张伟**：预算上限控制在120万'));
    expect(md, contains('`[00:03]` **Alex**：Agreed on the Q4 budget.'));
  });

  test('buildDocxBytes produces valid OpenXML zip archive', () {
    final bytes = DocumentExporter.buildDocxBytes(
      title: 'Q4 Budget & Review <Test>',
      segments: segments,
      summary: summary,
      speakerAliases: const {'1': '张伟'},
    );
    final archive = ZipDecoder().decodeBytes(bytes);
    final docFile = archive.findFile('word/document.xml');
    expect(docFile, isNotNull);
    final xml = utf8.decode(docFile!.content as List<int>);
    expect(xml, contains('Q4 Budget &amp; Review &lt;Test&gt;'));
    expect(xml, contains('张伟：预算上限控制在120万'));
  });

  test('buildPdfBytes generates valid PDF document bytes', () async {
    final bytes = await DocumentExporter.buildPdfBytes(
      title: 'Q4 Budget Review',
      segments: const [
        TranscriptSegment(
          id: '1',
          startMs: 1000,
          endMs: 2500,
          text: 'Agreed on Q4 budget.',
          speakerId: '1',
        ),
      ],
      fontOverride: pw.Font.helvetica(),
    );
    expect(bytes.length, greaterThan(100));
    expect(ascii.decode(bytes.sublist(0, 5)), '%PDF-');
  });

  test('AudioExporter.sliceWavBytes extracts speaker time ranges', () {
    // 10 seconds of 1000 bytes/sec PCM (44-byte WAV header + 10000 bytes)
    final wav = Uint8List(44 + 10000);
    final header = ByteData.sublistView(wav, 0, 44);
    header.setUint32(4, 36 + 10000, Endian.little);
    header.setUint32(24, 500, Endian.little); // sampleRate
    header.setUint32(28, 1000, Endian.little); // byteRate = 1000 B/s
    header.setUint16(32, 2, Endian.little); // blockAlign = 2
    header.setUint32(40, 10000, Endian.little);

    // Slice 1000ms..2500ms (1500 bytes)
    final sliced = AudioExporter.sliceWavBytes(wav, [segments.first]);
    expect(sliced.length, 44 + 1500);
    final outHeader = ByteData.sublistView(sliced, 0, 44);
    expect(outHeader.getUint32(40, Endian.little), 1500);
  });
}
