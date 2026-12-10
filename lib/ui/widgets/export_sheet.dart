import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../ai/stt_types.dart';
import '../../export/audio_exporter.dart';
import '../../export/document_exporter.dart';
import '../../state/recorder_controller.dart';
import '../../theme/app_theme.dart';

Future<void> showMultiFormatExportSheet(
  BuildContext context, {
  required RecordingReference reference,
  required RecordingViewData recording,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.bgCard,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => _ExportSheet(reference: reference, recording: recording),
  );
}

enum _ExportKind { document, audio }

class _ExportSheet extends StatefulWidget {
  const _ExportSheet({required this.reference, required this.recording});

  final RecordingReference reference;
  final RecordingViewData recording;

  @override
  State<_ExportSheet> createState() => _ExportSheetState();
}

class _ExportSheetState extends State<_ExportSheet> {
  _ExportKind _kind = _ExportKind.document;
  DocumentExportFormat _docFormat = DocumentExportFormat.markdown;
  AudioExportFormat _audioFormat = AudioExportFormat.wav;
  bool _includeSummary = true;
  bool _includeTimestamps = true;
  bool _onlyFilteredSpeaker = false;
  bool _exporting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.recording.text.trim().isEmpty &&
        widget.recording.segments.isEmpty &&
        widget.recording.path != null) {
      _kind = _ExportKind.audio;
    }
  }

  Future<void> _runExport() async {
    if (_exporting) return;
    setState(() {
      _exporting = true;
      _error = null;
    });

    final c = context.read<RecorderController>();
    final box = context.findRenderObject() as RenderBox?;
    try {
      final path = widget.recording.path;
      final speakers = path != null
          ? c.transcriptSpeakersForPath(path)
          : const <TranscriptSpeaker>[];
      final aliases = {for (final s in speakers) s.id: s.displayLabel};
      final segments = widget.recording.segments.isNotEmpty
          ? widget.recording.segments
          : segmentsFromPlainText(widget.recording.text);

      final file = _kind == _ExportKind.document
          ? await DocumentExporter.exportToTempFile(
              format: _docFormat,
              title: widget.recording.title,
              segments: segments,
              summary: c.summaryFor(widget.reference),
              speakerAliases: aliases,
              includeSummary: _includeSummary,
              includeTimestamps: _includeTimestamps,
            )
          : await AudioExporter.exportToTempFile(
              format: _audioFormat,
              sourcePath: path!,
              title: widget.recording.title,
              filterSegments:
                  _onlyFilteredSpeaker && c.filterSpeakerId != null
                  ? segments
                        .where((s) => s.speakerId == c.filterSpeakerId)
                        .toList()
                  : const [],
            );

      if (!mounted) return;
      Navigator.pop(context);
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path)],
          sharePositionOrigin: box == null
              ? null
              : box.localToGlobal(Offset.zero) & box.size,
        ),
      );
    } catch (e) {
      if (mounted) {
        setState(() => _error = e.toString().replaceFirst('Bad state: ', ''));
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.watch<RecorderController>();
    final hasText =
        widget.recording.text.trim().isNotEmpty ||
        widget.recording.segments.isNotEmpty;
    final hasAudio = widget.recording.path != null && !widget.recording.audioLocked;
    final hasSummary = c.summaryFor(widget.reference) != null;

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: AppColors.border,
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: Text(
                    '导出「${widget.recording.title}」',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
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
            const SizedBox(height: 8),
            SegmentedButton<_ExportKind>(
              segments: [
                ButtonSegment(
                  value: _ExportKind.document,
                  enabled: hasText,
                  label: const Text('文档与纪要'),
                  icon: const Icon(Icons.description_outlined, size: 18),
                ),
                ButtonSegment(
                  value: _ExportKind.audio,
                  enabled: hasAudio,
                  label: const Text('音频原声'),
                  icon: const Icon(Icons.graphic_eq_rounded, size: 18),
                ),
              ],
              selected: {_kind},
              onSelectionChanged: (v) => setState(() => _kind = v.first),
            ),
            const SizedBox(height: 16),
            if (_kind == _ExportKind.document) ...[
              Row(
                children: [
                  for (final fmt in DocumentExportFormat.values)
                    Expanded(
                      child: Padding(
                        padding: EdgeInsets.only(
                          right: fmt == DocumentExportFormat.values.last
                              ? 0
                              : 8,
                        ),
                        child: _FormatTile(
                          label: fmt.label,
                          subtitle: fmt.subtitle,
                          selected: _docFormat == fmt,
                          onTap: () => setState(() => _docFormat = fmt),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              if (hasSummary)
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('包含 AI 智能纪要与待办'),
                  value: _includeSummary,
                  onChanged: (v) => setState(() => _includeSummary = v),
                ),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: const Text('包含说话人时间戳'),
                value: _includeTimestamps,
                onChanged: (v) => setState(() => _includeTimestamps = v),
              ),
            ] else ...[
              Row(
                children: [
                  for (final fmt in AudioExportFormat.values)
                    Expanded(
                      child: Padding(
                        padding: EdgeInsets.only(
                          right: fmt == AudioExportFormat.values.last ? 0 : 8,
                        ),
                        child: _FormatTile(
                          label: fmt.label,
                          subtitle: fmt.subtitle,
                          selected: _audioFormat == fmt,
                          onTap: () => setState(() => _audioFormat = fmt),
                        ),
                      ),
                    ),
                ],
              ),
              if (c.filterSpeakerId != null &&
                  _audioFormat == AudioExportFormat.wav) ...[
                const SizedBox(height: 12),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('仅导出当前筛选发言人片段'),
                  value: _onlyFilteredSpeaker,
                  onChanged: (v) => setState(() => _onlyFilteredSpeaker = v),
                ),
              ],
            ],
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: const TextStyle(color: AppColors.coral, fontSize: 13),
              ),
            ],
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _exporting ? null : _runExport,
              icon: _exporting
                  ? const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.ios_share_rounded),
              label: Text(_exporting ? '正在生成文件…' : '生成并分享 / 保存到文件'),
            ),
          ],
        ),
      ),
    );
  }
}

class _FormatTile extends StatelessWidget {
  const _FormatTile({
    required this.label,
    required this.subtitle,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final String subtitle;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
        decoration: BoxDecoration(
          color: selected ? AppColors.accentSoft : AppColors.bg,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected ? AppColors.accent : AppColors.border,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: Column(
          children: [
            Text(
              label,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: selected ? AppColors.accent : AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 11,
                color: AppColors.textMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
