import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../ai/meeting_summary.dart';
import '../ai/stt_types.dart';

enum DocumentExportFormat {
  markdown('Markdown', 'md', '纯文本笔记 / Obsidian'),
  docx('Word 文档', 'docx', '可编辑会议纪要'),
  pdf('PDF 文档', 'pdf', '带排版长文档');

  const DocumentExportFormat(this.label, this.extension, this.subtitle);
  final String label;
  final String extension;
  final String subtitle;
}

class DocumentExporter {
  DocumentExporter._();

  static String _fmtMs(int ms) {
    final total = (ms / 1000).floor();
    final h = total ~/ 3600;
    final m = ((total % 3600) ~/ 60).toString().padLeft(2, '0');
    final s = (total % 60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }

  static String _speakerName(
    String? speakerId,
    Map<String, String> aliases,
  ) {
    final id = speakerId?.trim();
    if (id == null || id.isEmpty) return '';
    final alias = aliases[id]?.trim();
    return (alias != null && alias.isNotEmpty) ? alias : '说话人 $id';
  }

  static String _sanitizeFileName(String raw) {
    final cleaned = raw.replaceAll(RegExp(r'[\\/:*?"<>|]+'), '_').trim();
    return cleaned.isEmpty ? 'soundcore_note' : cleaned;
  }

  static String buildMarkdown({
    required String title,
    required List<TranscriptSegment> segments,
    MeetingSummary? summary,
    Map<String, String> speakerAliases = const {},
    bool includeSummary = true,
    bool includeTimestamps = true,
  }) {
    final buf = StringBuffer();
    buf.writeln('# $title');
    buf.writeln();

    if (includeSummary && summary != null && !summary.isEmpty) {
      if (summary.conclusions.isNotEmpty) {
        buf.writeln('## 核心结论');
        buf.writeln();
        for (final c in summary.conclusions) {
          buf.writeln('- $c');
        }
        buf.writeln();
      }
      if (summary.topics.isNotEmpty) {
        buf.writeln('## 话题分段');
        buf.writeln();
        for (final t in summary.topics) {
          final ts = includeTimestamps
              ? '[${_fmtMs(t.startMs)} - ${_fmtMs(t.endMs)}] '
              : '';
          buf.writeln('### $ts${t.title}');
          if (t.summary.isNotEmpty) {
            buf.writeln(t.summary);
          }
          buf.writeln();
        }
      }
      if (summary.actionItems.isNotEmpty) {
        buf.writeln('## 行动项 To-Do');
        buf.writeln();
        for (final item in summary.actionItems) {
          final check = item.done ? 'x' : ' ';
          final meta = [
            if (item.owner != null) '责任人: ${item.owner}',
            if (item.due != null) item.due!,
          ].join(' · ');
          buf.writeln(
            '- [$check] ${item.task}${meta.isEmpty ? '' : '（$meta）'}',
          );
        }
        buf.writeln();
      }
    }

    buf.writeln('## 原文逐字稿');
    buf.writeln();
    for (final seg in segments) {
      final speaker = _speakerName(seg.speakerId, speakerAliases);
      final ts = includeTimestamps && seg.hasTiming
          ? '`[${_fmtMs(seg.startMs)}]` '
          : '';
      if (speaker.isNotEmpty) {
        buf.writeln('$ts**$speaker**：${seg.text}');
      } else {
        buf.writeln('$ts${seg.text}');
      }
      buf.writeln();
    }
    return '${buf.toString().trimRight()}\n';
  }

  static String _xmlEscape(String input) => input
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');

  static String _docxParagraph(
    String text, {
    bool bold = false,
    int fontSizeHalfPt = 22,
  }) {
    final escaped = _xmlEscape(text);
    final bTag = bold ? '<w:b/>' : '';
    return '<w:p><w:r><w:rPr>$bTag<w:sz w:val="$fontSizeHalfPt"/></w:rPr>'
        '<w:t xml:space="preserve">$escaped</w:t></w:r></w:p>';
  }

  static Uint8List buildDocxBytes({
    required String title,
    required List<TranscriptSegment> segments,
    MeetingSummary? summary,
    Map<String, String> speakerAliases = const {},
    bool includeSummary = true,
    bool includeTimestamps = true,
  }) {
    final paragraphs = <String>[
      _docxParagraph(title, bold: true, fontSizeHalfPt: 34),
    ];

    if (includeSummary && summary != null && !summary.isEmpty) {
      if (summary.conclusions.isNotEmpty) {
        paragraphs.add(_docxParagraph('核心结论', bold: true, fontSizeHalfPt: 26));
        for (var i = 0; i < summary.conclusions.length; i++) {
          paragraphs.add(_docxParagraph('${i + 1}. ${summary.conclusions[i]}'));
        }
      }
      if (summary.topics.isNotEmpty) {
        paragraphs.add(_docxParagraph('话题分段', bold: true, fontSizeHalfPt: 26));
        for (final t in summary.topics) {
          final ts = includeTimestamps
              ? '[${_fmtMs(t.startMs)} - ${_fmtMs(t.endMs)}] '
              : '';
          paragraphs.add(_docxParagraph('$ts${t.title}', bold: true));
          if (t.summary.isNotEmpty) {
            paragraphs.add(_docxParagraph(t.summary));
          }
        }
      }
      if (summary.actionItems.isNotEmpty) {
        paragraphs.add(
          _docxParagraph('行动项 To-Do', bold: true, fontSizeHalfPt: 26),
        );
        for (final item in summary.actionItems) {
          final mark = item.done ? '[已完成]' : '[待办]';
          final meta = [
            if (item.owner != null) '责任人: ${item.owner}',
            if (item.due != null) item.due!,
          ].join(' · ');
          paragraphs.add(
            _docxParagraph(
              '$mark ${item.task}${meta.isEmpty ? '' : ' ($meta)'}',
            ),
          );
        }
      }
    }

    paragraphs.add(_docxParagraph('原文逐字稿', bold: true, fontSizeHalfPt: 26));
    for (final seg in segments) {
      final speaker = _speakerName(seg.speakerId, speakerAliases);
      final ts = includeTimestamps && seg.hasTiming
          ? '[${_fmtMs(seg.startMs)}] '
          : '';
      final line = speaker.isNotEmpty
          ? '$ts$speaker：${seg.text}'
          : '$ts${seg.text}';
      paragraphs.add(_docxParagraph(line));
    }

    final documentXml = '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:body>
    ${paragraphs.join('\n    ')}
    <w:sectPr/>
  </w:body>
</w:document>''';

    const contentTypesXml = '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
</Types>''';

    const relsXml = '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
</Relationships>''';

    final archive = Archive()
      ..addFile(_utf8File('[Content_Types].xml', contentTypesXml))
      ..addFile(_utf8File('_rels/.rels', relsXml))
      ..addFile(_utf8File('word/document.xml', documentXml));

    final encoded = ZipEncoder().encode(archive);
    return Uint8List.fromList(encoded);
  }

  static ArchiveFile _utf8File(String name, String content) {
    final bytes = utf8.encode(content);
    return ArchiveFile(name, bytes.length, bytes);
  }

  static Future<pw.Font?> _tryLoadSystemCjkFont() async {
    const candidates = [
      '/System/Library/Fonts/Supplemental/Arial Unicode.ttf',
      '/System/Library/Fonts/STHeiti Light.ttc',
      '/System/Library/Fonts/PingFang.ttc',
      '/system/fonts/NotoSansCJK-Regular.ttc',
      '/system/fonts/DroidSansFallback.ttf',
    ];
    for (final path in candidates) {
      try {
        final file = File(path);
        if (await file.exists()) {
          final bytes = await file.readAsBytes();
          return pw.Font.ttf(ByteData.sublistView(bytes));
        }
      } catch (_) {}
    }
    return null;
  }

  static Future<Uint8List> buildPdfBytes({
    required String title,
    required List<TranscriptSegment> segments,
    MeetingSummary? summary,
    Map<String, String> speakerAliases = const {},
    bool includeSummary = true,
    bool includeTimestamps = true,
    pw.Font? fontOverride,
  }) async {
    final cjkFont = fontOverride ?? await _tryLoadSystemCjkFont();
    final theme = cjkFont != null
        ? pw.ThemeData.withFont(base: cjkFont, bold: cjkFont)
        : pw.ThemeData.base();

    final doc = pw.Document(theme: theme);
    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(32),
        build: (context) {
          final widgets = <pw.Widget>[
            pw.Text(
              title,
              style: pw.TextStyle(
                fontSize: 20,
                fontWeight: pw.FontWeight.bold,
              ),
            ),
            pw.SizedBox(height: 12),
          ];

          if (includeSummary && summary != null && !summary.isEmpty) {
            if (summary.conclusions.isNotEmpty) {
              widgets.add(
                pw.Text(
                  '核心结论',
                  style: pw.TextStyle(
                    fontSize: 14,
                    fontWeight: pw.FontWeight.bold,
                  ),
                ),
              );
              widgets.add(pw.SizedBox(height: 6));
              for (var i = 0; i < summary.conclusions.length; i++) {
                widgets.add(
                  pw.Padding(
                    padding: const pw.EdgeInsets.only(bottom: 4),
                    child: pw.Text('${i + 1}. ${summary.conclusions[i]}'),
                  ),
                );
              }
              widgets.add(pw.SizedBox(height: 10));
            }
            if (summary.topics.isNotEmpty) {
              widgets.add(
                pw.Text(
                  '话题分段',
                  style: pw.TextStyle(
                    fontSize: 14,
                    fontWeight: pw.FontWeight.bold,
                  ),
                ),
              );
              widgets.add(pw.SizedBox(height: 6));
              for (final t in summary.topics) {
                final ts = includeTimestamps
                    ? '[${_fmtMs(t.startMs)} - ${_fmtMs(t.endMs)}] '
                    : '';
                widgets.add(
                  pw.Text(
                    '$ts${t.title}',
                    style: pw.TextStyle(fontWeight: pw.FontWeight.bold),
                  ),
                );
                if (t.summary.isNotEmpty) {
                  widgets.add(pw.Text(t.summary));
                }
                widgets.add(pw.SizedBox(height: 4));
              }
              widgets.add(pw.SizedBox(height: 8));
            }
            if (summary.actionItems.isNotEmpty) {
              widgets.add(
                pw.Text(
                  '行动项 To-Do',
                  style: pw.TextStyle(
                    fontSize: 14,
                    fontWeight: pw.FontWeight.bold,
                  ),
                ),
              );
              widgets.add(pw.SizedBox(height: 6));
              for (final item in summary.actionItems) {
                final mark = item.done ? '[x]' : '[ ]';
                final meta = [
                  if (item.owner != null) '责任人: ${item.owner}',
                  if (item.due != null) item.due!,
                ].join(' · ');
                widgets.add(
                  pw.Padding(
                    padding: const pw.EdgeInsets.only(bottom: 3),
                    child: pw.Text(
                      '$mark ${item.task}${meta.isEmpty ? '' : ' ($meta)'}',
                    ),
                  ),
                );
              }
              widgets.add(pw.SizedBox(height: 10));
            }
          }

          widgets.add(
            pw.Text(
              '原文逐字稿',
              style: pw.TextStyle(
                fontSize: 14,
                fontWeight: pw.FontWeight.bold,
              ),
            ),
          );
          widgets.add(pw.SizedBox(height: 6));
          for (final seg in segments) {
            final speaker = _speakerName(seg.speakerId, speakerAliases);
            final ts = includeTimestamps && seg.hasTiming
                ? '[${_fmtMs(seg.startMs)}] '
                : '';
            final line = speaker.isNotEmpty
                ? '$ts$speaker：${seg.text}'
                : '$ts${seg.text}';
            widgets.add(
              pw.Padding(
                padding: const pw.EdgeInsets.only(bottom: 6),
                child: pw.Text(line),
              ),
            );
          }
          return widgets;
        },
      ),
    );
    return doc.save();
  }

  static Future<File> exportToTempFile({
    required DocumentExportFormat format,
    required String title,
    required List<TranscriptSegment> segments,
    MeetingSummary? summary,
    Map<String, String> speakerAliases = const {},
    bool includeSummary = true,
    bool includeTimestamps = true,
  }) async {
    final dir = await getTemporaryDirectory();
    final safeName = _sanitizeFileName(title);
    final outFile = File(p.join(dir.path, '$safeName.${format.extension}'));

    switch (format) {
      case DocumentExportFormat.markdown:
        final md = buildMarkdown(
          title: title,
          segments: segments,
          summary: summary,
          speakerAliases: speakerAliases,
          includeSummary: includeSummary,
          includeTimestamps: includeTimestamps,
        );
        await outFile.writeAsString(md, flush: true);
      case DocumentExportFormat.docx:
        final bytes = buildDocxBytes(
          title: title,
          segments: segments,
          summary: summary,
          speakerAliases: speakerAliases,
          includeSummary: includeSummary,
          includeTimestamps: includeTimestamps,
        );
        await outFile.writeAsBytes(bytes, flush: true);
      case DocumentExportFormat.pdf:
        final bytes = await buildPdfBytes(
          title: title,
          segments: segments,
          summary: summary,
          speakerAliases: speakerAliases,
          includeSummary: includeSummary,
          includeTimestamps: includeTimestamps,
        );
        await outFile.writeAsBytes(bytes, flush: true);
    }
    return outFile;
  }
}
