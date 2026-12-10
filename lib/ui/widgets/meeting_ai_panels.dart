import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../ai/stt_types.dart';
import '../../state/recorder_controller.dart';
import '../../theme/app_theme.dart';
import 'widgets.dart';

String _fmtMs(int ms) {
  final total = (ms / 1000).floor();
  final h = total ~/ 3600;
  final m = ((total % 3600) ~/ 60).toString().padLeft(2, '0');
  final s = (total % 60).toString().padLeft(2, '0');
  return h > 0 ? '$h:$m:$s' : '$m:$s';
}

/// AI Summary tab content: conclusions, clickable topic timeline, and To-Do checklist.
class MeetingSummaryPanel extends StatelessWidget {
  const MeetingSummaryPanel({
    super.key,
    required this.reference,
    required this.recording,
    required this.fileReady,
  });

  final RecordingReference reference;
  final RecordingViewData recording;
  final bool fileReady;

  @override
  Widget build(BuildContext context) {
    final c = context.watch<RecorderController>();
    final summary = c.summaryFor(reference);
    final busy = c.isSummarizing(reference);
    final error = c.summaryErrorFor(reference);

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
          children: [
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: SurfaceCard(
                  borderColor: AppColors.coral.withValues(alpha: 0.4),
                  child: Text(
                    error,
                    style: const TextStyle(color: AppColors.coral, fontSize: 13),
                  ),
                ),
              ),
            if (summary == null)
              SurfaceCard(
                borderColor: AppColors.violet.withValues(alpha: 0.3),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.auto_awesome_rounded,
                          color: AppColors.accent,
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        const Text(
                          'AI 智能纪要',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: AppColors.textPrimary,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      '自动提炼本篇录音的核心结论、带时间轴的话题分段，以及行动项（To-Do）与责任人。',
                      style: TextStyle(
                        fontSize: 14,
                        color: AppColors.textSecondary,
                        height: 1.5,
                      ),
                    ),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      onPressed: busy || recording.text.trim().isEmpty
                          ? null
                          : () => c.generateMeetingSummary(reference),
                      icon: busy
                          ? const SizedBox.square(
                              dimension: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.auto_awesome_rounded),
                      label: Text(busy ? '正在生成纪要…' : '生成智能纪要'),
                    ),
                  ],
                ),
              )
            else ...[
              if (summary.conclusions.isNotEmpty) ...[
                SurfaceCard(
                  borderColor: AppColors.accent.withValues(alpha: 0.35),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Row(
                        children: [
                          Icon(
                            Icons.auto_awesome_rounded,
                            color: AppColors.accent,
                            size: 18,
                          ),
                          SizedBox(width: 8),
                          Text(
                            '核心结论',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: AppColors.textPrimary,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      for (var i = 0; i < summary.conclusions.length; i++)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${i + 1}. ',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.accent,
                                ),
                              ),
                              Expanded(
                                child: Text(
                                  summary.conclusions[i],
                                  style: const TextStyle(
                                    fontSize: 14,
                                    height: 1.5,
                                    color: AppColors.textPrimary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
              ],
              if (summary.topics.isNotEmpty) ...[
                SurfaceCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '话题分段',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 10),
                      for (final topic in summary.topics)
                        InkWell(
                          borderRadius: BorderRadius.circular(10),
                          onTap: fileReady && topic.startMs >= 0
                              ? () => unawaited(
                                  c.seekToSegment(
                                    TranscriptSegment(
                                      id: 'topic_${topic.startMs}',
                                      startMs: topic.startMs,
                                      endMs: topic.endMs,
                                      text: topic.title,
                                    ),
                                    path: recording.path,
                                    fileId: recording.reference.fileId,
                                  ),
                                )
                              : null,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              vertical: 8,
                              horizontal: 6,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: AppColors.accentSoft,
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Text(
                                        '${_fmtMs(topic.startMs)} - ${_fmtMs(topic.endMs)}',
                                        style: const TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                          color: AppColors.accent,
                                          fontFeatures: [
                                            FontFeature.tabularFigures(),
                                          ],
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        topic.title,
                                        style: const TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w600,
                                          color: AppColors.textPrimary,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                if (topic.summary.isNotEmpty) ...[
                                  const SizedBox(height: 4),
                                  Text(
                                    topic.summary,
                                    style: const TextStyle(
                                      fontSize: 13,
                                      color: AppColors.textSecondary,
                                      height: 1.45,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
              ],
              if (summary.actionItems.isNotEmpty) ...[
                SurfaceCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '行动项 To-Do',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 6),
                      for (final item in summary.actionItems)
                        CheckboxListTile(
                          value: item.done,
                          controlAffinity: ListTileControlAffinity.leading,
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          title: Text(
                            item.task,
                            style: TextStyle(
                              fontSize: 14,
                              color: item.done
                                  ? AppColors.textMuted
                                  : AppColors.textPrimary,
                              decoration: item.done
                                  ? TextDecoration.lineThrough
                                  : null,
                            ),
                          ),
                          subtitle: (item.owner != null || item.due != null)
                              ? Padding(
                                  padding: const EdgeInsets.only(top: 4),
                                  child: Wrap(
                                    spacing: 8,
                                    children: [
                                      if (item.owner != null)
                                        Text(
                                          '责任人: ${item.owner}',
                                          style: const TextStyle(
                                            fontSize: 12,
                                            color: AppColors.accent,
                                          ),
                                        ),
                                      if (item.due != null)
                                        Text(
                                          item.due!,
                                          style: const TextStyle(
                                            fontSize: 12,
                                            color: AppColors.textMuted,
                                          ),
                                        ),
                                    ],
                                  ),
                                )
                              : null,
                          onChanged: (_) =>
                              c.toggleActionItemDone(reference, item.id),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
              ],
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: busy
                      ? null
                      : () => c.generateMeetingSummary(reference),
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: Text(busy ? '正在重新生成…' : '重新生成纪要'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Single-recording AI Q&A chat panel with clickable timestamp citations.
class SingleRecordingQaPanel extends StatefulWidget {
  const SingleRecordingQaPanel({
    super.key,
    required this.reference,
    required this.recording,
    required this.fileReady,
  });

  final RecordingReference reference;
  final RecordingViewData recording;
  final bool fileReady;

  @override
  State<SingleRecordingQaPanel> createState() => _SingleRecordingQaPanelState();
}

class _SingleRecordingQaPanelState extends State<SingleRecordingQaPanel> {
  final _input = TextEditingController();
  bool _sending = false;

  static const _quickPrompts = [
    '整理此次沟通的三个核心观点',
    '提取所有待办事项与责任人',
    '有哪些争议或待确认的问题？',
  ];

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _send(String text) async {
    final q = text.trim();
    if (q.isEmpty || _sending) return;
    _input.clear();
    setState(() => _sending = true);
    try {
      await context.read<RecorderController>().askRecordingQuestion(
        widget.reference,
        q,
      );
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.watch<RecorderController>();
    final messages = c.qaHistoryFor(widget.reference);

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: Column(
          children: [
            Expanded(
              child: messages.isEmpty
                  ? ListView(
                      padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
                      children: [
                        SurfaceCard(
                          borderColor: AppColors.accent.withValues(alpha: 0.25),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Row(
                                children: [
                                  Icon(
                                    Icons.auto_awesome_rounded,
                                    color: AppColors.accent,
                                    size: 18,
                                  ),
                                  SizedBox(width: 8),
                                  Text(
                                    '向这篇录音提问',
                                    style: TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              const Text(
                                '直接用自然语言提问，AI 会结合发言人与时间轴快速定位细节。',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: AppColors.textSecondary,
                                ),
                              ),
                              const SizedBox(height: 12),
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  for (final prompt in _quickPrompts)
                                    ActionChip(
                                      label: Text(prompt),
                                      onPressed: () => _send(prompt),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
                      itemCount: messages.length,
                      itemBuilder: (context, index) {
                        final msg = messages[index];
                        final isUser = msg.role == 'user';
                        return Align(
                          alignment: isUser
                              ? Alignment.centerRight
                              : Alignment.centerLeft,
                          child: Container(
                            margin: const EdgeInsets.only(bottom: 10),
                            padding: const EdgeInsets.all(12),
                            constraints: const BoxConstraints(maxWidth: 600),
                            decoration: BoxDecoration(
                              color: isUser
                                  ? AppColors.accent
                                  : AppColors.bgCard,
                              borderRadius: BorderRadius.circular(14),
                              border: isUser
                                  ? null
                                  : Border.all(color: AppColors.border),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                SelectableText(
                                  msg.text,
                                  style: TextStyle(
                                    fontSize: 14,
                                    height: 1.5,
                                    color: isUser
                                        ? Colors.white
                                        : AppColors.textPrimary,
                                  ),
                                ),
                                if (msg.citations.isNotEmpty) ...[
                                  const SizedBox(height: 8),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 6,
                                    children: [
                                      for (final cite in msg.citations)
                                        if (cite.startMs != null)
                                          ActionChip(
                                            visualDensity:
                                                VisualDensity.compact,
                                            avatar: const Icon(
                                              Icons.play_arrow_rounded,
                                              size: 14,
                                              color: AppColors.accent,
                                            ),
                                            label: Text(_fmtMs(cite.startMs!)),
                                            onPressed: widget.fileReady
                                                ? () => unawaited(
                                                    c.seekToSegment(
                                                      TranscriptSegment(
                                                        id: 'cite_${cite.startMs}',
                                                        startMs: cite.startMs!,
                                                        endMs: cite.startMs!,
                                                        text:
                                                            cite.excerpt ?? '',
                                                      ),
                                                      path:
                                                          widget.recording.path,
                                                      fileId: widget
                                                          .recording
                                                          .reference
                                                          .fileId,
                                                    ),
                                                  )
                                                : null,
                                          ),
                                    ],
                                  ),
                                ],
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 6, 20, 12),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _input,
                      decoration: InputDecoration(
                        hintText: '针对本篇录音提问…',
                        isDense: true,
                        filled: true,
                        fillColor: AppColors.bgCard,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(24),
                          borderSide: const BorderSide(color: AppColors.border),
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 10,
                        ),
                      ),
                      onSubmitted: _send,
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    onPressed: _sending ? null : () => _send(_input.text),
                    icon: _sending
                        ? const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.send_rounded),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Modal bottom sheet for cross-recording AI search and Q&A from HomeScreen.
Future<void> showCrossNoteQaSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.bg,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (_) => const _CrossNoteQaSheet(),
  );
}

class _CrossNoteQaSheet extends StatefulWidget {
  const _CrossNoteQaSheet();

  @override
  State<_CrossNoteQaSheet> createState() => _CrossNoteQaSheetState();
}

class _CrossNoteQaSheetState extends State<_CrossNoteQaSheet> {
  final _input = TextEditingController();

  static const _prompts = [
    '汇总最近的待办事项',
    '上周会议的核心结论是什么？',
    '有哪些需要我跟进的事项？',
  ];

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _send(String text) {
    final q = text.trim();
    if (q.isEmpty) return;
    _input.clear();
    unawaited(context.read<RecorderController>().askCrossNoteQuestion(q));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.watch<RecorderController>();
    final messages = c.crossNoteQaHistory;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.78,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 12, 8),
                child: Row(
                  children: [
                    const Icon(
                      Icons.auto_awesome_rounded,
                      color: AppColors.accent,
                      size: 20,
                    ),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        '跨篇 AI 问答',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: messages.isEmpty
                    ? ListView(
                        padding: const EdgeInsets.all(20),
                        children: [
                          const Text(
                            '向所有本地录音笔记提问，AI 会自动检索相关录音片段并附带来源引用。',
                            style: TextStyle(
                              fontSize: 14,
                              color: AppColors.textSecondary,
                              height: 1.5,
                            ),
                          ),
                          const SizedBox(height: 14),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final p in _prompts)
                                ActionChip(
                                  label: Text(p),
                                  onPressed: c.crossNoteQaBusy
                                      ? null
                                      : () => _send(p),
                                ),
                            ],
                          ),
                        ],
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.all(16),
                        itemCount: messages.length,
                        itemBuilder: (context, index) {
                          final msg = messages[index];
                          final isUser = msg.role == 'user';
                          return Align(
                            alignment: isUser
                                ? Alignment.centerRight
                                : Alignment.centerLeft,
                            child: Container(
                              margin: const EdgeInsets.only(bottom: 10),
                              padding: const EdgeInsets.all(12),
                              constraints: const BoxConstraints(maxWidth: 560),
                              decoration: BoxDecoration(
                                color: isUser
                                    ? AppColors.accent
                                    : AppColors.bgCard,
                                borderRadius: BorderRadius.circular(14),
                                border: isUser
                                    ? null
                                    : Border.all(color: AppColors.border),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  SelectableText(
                                    msg.text,
                                    style: TextStyle(
                                      fontSize: 14,
                                      height: 1.5,
                                      color: isUser
                                          ? Colors.white
                                          : AppColors.textPrimary,
                                    ),
                                  ),
                                  if (msg.citations.isNotEmpty) ...[
                                    const SizedBox(height: 8),
                                    Wrap(
                                      spacing: 6,
                                      runSpacing: 6,
                                      children: [
                                        for (final cite in msg.citations)
                                          Chip(
                                            visualDensity:
                                                VisualDensity.compact,
                                            avatar: const Icon(
                                              Icons.graphic_eq_rounded,
                                              size: 14,
                                              color: AppColors.accent,
                                            ),
                                            label: Text(
                                              cite.startMs != null
                                                  ? '${cite.title} · ${_fmtMs(cite.startMs!)}'
                                                  : cite.title,
                                              style: const TextStyle(
                                                fontSize: 11,
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          );
                        },
                      ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _input,
                        decoration: InputDecoration(
                          hintText: '例如：某人在会上对预算提了什么意见？',
                          isDense: true,
                          filled: true,
                          fillColor: AppColors.bgCard,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(24),
                            borderSide: const BorderSide(
                              color: AppColors.border,
                            ),
                          ),
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 10,
                          ),
                        ),
                        onSubmitted: _send,
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton.filled(
                      onPressed: c.crossNoteQaBusy
                          ? null
                          : () => _send(_input.text),
                      icon: c.crossNoteQaBusy
                          ? const SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.send_rounded),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
