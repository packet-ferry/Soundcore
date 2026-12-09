import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../ai/meeting_summary.dart';

/// Persists AI-generated meeting summaries and To-Do states per recording key.
class MeetingSummaryStore {
  MeetingSummaryStore._();

  static const _fileName = 'meeting_summaries.json';
  static Future<void> _pendingSave = Future<void>.value();

  static Future<File> _file() async {
    Directory base;
    try {
      base = await getApplicationDocumentsDirectory();
    } catch (_) {
      base = Directory.systemTemp;
    }
    final dir = Directory(p.join(base.path, 'AnkerRecorder'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return File(p.join(dir.path, _fileName));
  }

  static Future<Map<String, MeetingSummary>> load() async {
    try {
      final file = await _file();
      if (!await file.exists()) return {};
      final decoded = jsonDecode(await file.readAsString());
      return decode(decoded);
    } catch (e) {
      debugPrint('[MeetingSummaryStore] load failed: $e');
      return {};
    }
  }

  @visibleForTesting
  static Map<String, MeetingSummary> decode(Object? raw) {
    if (raw is! Map) return {};
    final summariesRaw = raw['summaries'];
    if (summariesRaw is! Map) return {};
    final result = <String, MeetingSummary>{};
    for (final entry in summariesRaw.entries) {
      final key = '${entry.key}'.trim();
      if (key.isEmpty) continue;
      final summary = MeetingSummary.fromJson(entry.value);
      if (summary != null) result[key] = summary;
    }
    return result;
  }

  @visibleForTesting
  static Map<String, dynamic> encode(Map<String, MeetingSummary> summaries) => {
    'version': 1,
    'summaries': summaries.map((k, v) => MapEntry(k, v.toJson())),
  };

  static Future<void> save(
    Map<String, MeetingSummary> summaries, {
    bool strict = false,
  }) {
    final copy = Map<String, MeetingSummary>.from(summaries);
    final op = _pendingSave.then((_) => _write(copy, strict));
    _pendingSave = op.catchError((Object _) {});
    return op;
  }

  static Future<void> _write(
    Map<String, MeetingSummary> summaries,
    bool strict,
  ) async {
    try {
      final file = await _file();
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(
        const JsonEncoder.withIndent('  ').convert(encode(summaries)),
        flush: true,
      );
      await tmp.rename(file.path);
    } catch (e) {
      debugPrint('[MeetingSummaryStore] save failed: $e');
      if (strict) rethrow;
    }
  }
}
