import 'dart:convert';

/// Topic chapter extracted from a recording.
class MeetingTopic {
  const MeetingTopic({
    required this.title,
    required this.startMs,
    required this.endMs,
    required this.summary,
  });

  final String title;
  final int startMs;
  final int endMs;
  final String summary;

  Map<String, dynamic> toJson() => {
    'title': title,
    'startMs': startMs,
    'endMs': endMs,
    'summary': summary,
  };

  static MeetingTopic? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final title = '${raw['title'] ?? ''}'.trim();
    final summary = '${raw['summary'] ?? ''}'.trim();
    if (title.isEmpty && summary.isEmpty) return null;
    final startMs = (raw['startMs'] as num?)?.round() ?? 0;
    final endMs = (raw['endMs'] as num?)?.round() ?? startMs;
    return MeetingTopic(
      title: title.isEmpty ? '议题' : title,
      startMs: startMs < 0 ? 0 : startMs,
      endMs: endMs < startMs ? startMs : endMs,
      summary: summary,
    );
  }
}

/// Action item (To-Do) with optional assignee and due date.
class MeetingActionItem {
  const MeetingActionItem({
    required this.id,
    required this.task,
    this.owner,
    this.due,
    this.done = false,
  });

  final String id;
  final String task;
  final String? owner;
  final String? due;
  final bool done;

  MeetingActionItem copyWith({bool? done}) => MeetingActionItem(
    id: id,
    task: task,
    owner: owner,
    due: due,
    done: done ?? this.done,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'task': task,
    if (owner != null && owner!.isNotEmpty) 'owner': owner,
    if (due != null && due!.isNotEmpty) 'due': due,
    'done': done,
  };

  static MeetingActionItem? fromJson(Object? raw, {int index = 0}) {
    if (raw is! Map) return null;
    final task = '${raw['task'] ?? ''}'.trim();
    if (task.isEmpty) return null;
    final id = '${raw['id'] ?? ''}'.trim();
    final ownerRaw = raw['owner']?.toString().trim();
    final dueRaw = raw['due']?.toString().trim();
    return MeetingActionItem(
      id: id.isEmpty ? 'todo_$index' : id,
      task: task,
      owner: ownerRaw == null || ownerRaw.isEmpty ? null : ownerRaw,
      due: dueRaw == null || dueRaw.isEmpty ? null : dueRaw,
      done: raw['done'] == true,
    );
  }
}

/// Structured AI summary for one recording.
class MeetingSummary {
  const MeetingSummary({
    required this.conclusions,
    required this.topics,
    required this.actionItems,
    required this.generatedAtMs,
    this.model,
    this.sourceRevision = 0,
  });

  final List<String> conclusions;
  final List<MeetingTopic> topics;
  final List<MeetingActionItem> actionItems;
  final int generatedAtMs;
  final String? model;
  final int sourceRevision;

  bool get isEmpty =>
      conclusions.isEmpty && topics.isEmpty && actionItems.isEmpty;

  MeetingSummary copyWith({List<MeetingActionItem>? actionItems}) =>
      MeetingSummary(
        conclusions: conclusions,
        topics: topics,
        actionItems: actionItems ?? this.actionItems,
        generatedAtMs: generatedAtMs,
        model: model,
        sourceRevision: sourceRevision,
      );

  Map<String, dynamic> toJson() => {
    'conclusions': conclusions,
    'topics': topics.map((t) => t.toJson()).toList(),
    'actionItems': actionItems.map((a) => a.toJson()).toList(),
    'generatedAtMs': generatedAtMs,
    if (model != null && model!.isNotEmpty) 'model': model,
    'sourceRevision': sourceRevision,
  };

  static MeetingSummary? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final conclusions = <String>[
      for (final item in (raw['conclusions'] as List? ?? const []))
        if ('$item'.trim().isNotEmpty) '$item'.trim(),
    ];
    final topics = <MeetingTopic>[
      for (final item in (raw['topics'] as List? ?? const []))
        ?MeetingTopic.fromJson(item),
    ];
    final rawActions = raw['actionItems'] as List? ?? const [];
    final actionItems = <MeetingActionItem>[];
    for (var i = 0; i < rawActions.length; i++) {
      final parsed = MeetingActionItem.fromJson(rawActions[i], index: i);
      if (parsed != null) actionItems.add(parsed);
    }
    if (conclusions.isEmpty && topics.isEmpty && actionItems.isEmpty) {
      return null;
    }
    return MeetingSummary(
      conclusions: conclusions,
      topics: topics,
      actionItems: actionItems,
      generatedAtMs: (raw['generatedAtMs'] as num?)?.round() ?? 0,
      model: raw['model']?.toString(),
      sourceRevision: (raw['sourceRevision'] as num?)?.round() ?? 0,
    );
  }

  /// Parse structured JSON returned by an LLM (stripping optional markdown fences).
  static MeetingSummary? parseLlmResponse(
    String rawText, {
    String? model,
    int sourceRevision = 0,
  }) {
    var cleaned = rawText.trim();
    if (cleaned.startsWith('```')) {
      cleaned = cleaned
          .replaceFirst(RegExp(r'^```(?:json)?\s*', caseSensitive: false), '')
          .replaceFirst(RegExp(r'\s*```$'), '')
          .trim();
    }
    final decoded = jsonDecode(cleaned);
    if (decoded is! Map) return null;
    return MeetingSummary.fromJson({
      ...decoded,
      'generatedAtMs': DateTime.now().millisecondsSinceEpoch,
      'model': ?model,
      'sourceRevision': sourceRevision,
    });
  }
}

/// Citation linking an AI answer back to a recording and timestamp.
class QaCitation {
  const QaCitation({
    required this.recordingKey,
    required this.title,
    this.startMs,
    this.excerpt,
  });

  final String recordingKey;
  final String title;
  final int? startMs;
  final String? excerpt;
}

/// One turn in a single-note or cross-note AI Q&A conversation.
class AiQaMessage {
  const AiQaMessage({
    required this.role,
    required this.text,
    this.citations = const [],
  });

  /// `'user'` | `'assistant'`
  final String role;
  final String text;
  final List<QaCitation> citations;
}
