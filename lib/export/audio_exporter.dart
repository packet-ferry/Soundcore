import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../ai/stt_types.dart';
import '../audio/ogg_opus.dart';
import '../audio/opus_wave.dart';

enum AudioExportFormat {
  wav('WAV', 'wav', '无损 PCM 音频'),
  oggOpus('Ogg / Opus', 'ogg', '高压缩原始音频'),
  m4a('M4A (AAC)', 'm4a', 'Apple 通用格式');

  const AudioExportFormat(this.label, this.extension, this.subtitle);
  final String label;
  final String extension;
  final String subtitle;
}

class AudioExporter {
  AudioExporter._();

  static const _channel = MethodChannel('anker_recorder/audio_export');

  static String _sanitizeFileName(String raw) {
    final cleaned = raw.replaceAll(RegExp(r'[\\/:*?"<>|]+'), '_').trim();
    return cleaned.isEmpty ? 'soundcore_audio' : cleaned;
  }

  /// Slice a standard PCM16 WAV byte buffer to only include [segments].
  @visibleForTestingFallback
  static Uint8List sliceWavBytes(
    Uint8List wavBytes,
    List<TranscriptSegment> segments,
  ) {
    if (wavBytes.length <= 44 || segments.isEmpty) return wavBytes;
    final header = ByteData.sublistView(wavBytes, 0, 44);
    final sampleRate = header.getUint32(24, Endian.little);
    final byteRate = header.getUint32(28, Endian.little);
    final blockAlign = header.getUint16(32, Endian.little);
    if (sampleRate == 0 || byteRate == 0 || blockAlign == 0) return wavBytes;

    final pcmStart = 44;
    final pcmTotal = wavBytes.length - pcmStart;
    final outPcm = BytesBuilder(copy: false);

    for (final seg in segments) {
      if (!seg.hasTiming) continue;
      var startByte = ((seg.startMs * byteRate) ~/ 1000);
      var endByte = ((seg.endMs * byteRate) ~/ 1000);
      startByte = (startByte ~/ blockAlign) * blockAlign;
      endByte = (endByte ~/ blockAlign) * blockAlign;
      if (startByte < 0) startByte = 0;
      if (endByte > pcmTotal) endByte = pcmTotal;
      if (endByte <= startByte) continue;
      outPcm.add(
        Uint8List.sublistView(wavBytes, pcmStart + startByte, pcmStart + endByte),
      );
    }

    final sliced = outPcm.toBytes();
    if (sliced.isEmpty) return wavBytes;

    final result = Uint8List(44 + sliced.length);
    result.setRange(0, 44, wavBytes.sublist(0, 44));
    result.setRange(44, result.length, sliced);
    final outHeader = ByteData.sublistView(result, 0, 44);
    outHeader.setUint32(4, 36 + sliced.length, Endian.little);
    outHeader.setUint32(40, sliced.length, Endian.little);
    return result;
  }

  static Future<File> exportToTempFile({
    required AudioExportFormat format,
    required String sourcePath,
    required String title,
    List<TranscriptSegment> filterSegments = const [],
  }) async {
    final source = File(sourcePath);
    if (!await source.exists()) {
      throw StateError('找不到本地录音文件，请先下载后再导出');
    }

    final dir = await getTemporaryDirectory();
    final safeName = _sanitizeFileName(title);
    final outPath = p.join(dir.path, '$safeName.${format.extension}');
    final outFile = File(outPath);

    switch (format) {
      case AudioExportFormat.wav:
        final wavPath = sourcePath.endsWith('.wav')
            ? sourcePath
            : await OpusWave.convertRawFile(sourcePath);
        if (filterSegments.any((s) => s.hasTiming)) {
          final bytes = await File(wavPath).readAsBytes();
          final sliced = sliceWavBytes(bytes, filterSegments);
          await outFile.writeAsBytes(sliced, flush: true);
        } else {
          await File(wavPath).copy(outPath);
        }
        return outFile;

      case AudioExportFormat.oggOpus:
        final oggPath = sourcePath.endsWith('.ogg')
            ? sourcePath
            : await OggOpus.ensurePlayable(sourcePath);
        await File(oggPath).copy(outPath);
        return outFile;

      case AudioExportFormat.m4a:
        final wavPath = sourcePath.endsWith('.wav')
            ? sourcePath
            : await OpusWave.convertRawFile(sourcePath);
        if (Platform.isMacOS) {
          final result = await Process.run('afconvert', [
            '-f',
            'm4af',
            '-d',
            'aac',
            wavPath,
            outPath,
          ]);
          if (result.exitCode == 0 && await outFile.exists()) {
            return outFile;
          }
        }
        try {
          final converted = await _channel.invokeMethod<String>('exportM4a', {
            'sourcePath': wavPath,
            'targetPath': outPath,
          });
          if (converted != null && await File(converted).exists()) {
            return File(converted);
          }
        } on MissingPluginException {
          throw StateError('当前平台暂不支持直接编码 M4A，请选择 WAV 或 Ogg/Opus');
        }
        throw StateError('M4A 转码失败，请尝试导出 WAV');
    }
  }
}

const visibleForTestingFallback = Object();
