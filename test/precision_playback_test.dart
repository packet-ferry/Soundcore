import 'package:anker_recorder/ai/stt_types.dart';
import 'package:anker_recorder/state/recorder_controller.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const segments = [
    TranscriptSegment(
      id: '1',
      startMs: 1000,
      endMs: 2000,
      text: 'Speaker 1 first',
      speakerId: '1',
    ),
    TranscriptSegment(
      id: '2',
      startMs: 2500,
      endMs: 4000,
      text: 'Speaker 2 reply',
      speakerId: '2',
    ),
    TranscriptSegment(
      id: '3',
      startMs: 7000,
      endMs: 9000,
      text: 'Speaker 1 second',
      speakerId: '1',
    ),
  ];

  test('speaker filter jumps to first and subsequent matching segments', () {
    // Before first matching segment
    expect(
      RecorderController.precisionSeekTargetMs(
        posMs: 200,
        segments: segments,
        filterSpeakerId: '1',
      ),
      1000,
    );
    // Inside first matching segment -> stay
    expect(
      RecorderController.precisionSeekTargetMs(
        posMs: 1500,
        segments: segments,
        filterSpeakerId: '1',
      ),
      isNull,
    );
    // Inside speaker 2 segment -> jump to speaker 1 next segment at 7000ms
    expect(
      RecorderController.precisionSeekTargetMs(
        posMs: 3000,
        segments: segments,
        filterSpeakerId: '1',
      ),
      7000,
    );
    // Past last matching segment -> -1 (pause)
    expect(
      RecorderController.precisionSeekTargetMs(
        posMs: 9500,
        segments: segments,
        filterSpeakerId: '1',
      ),
      -1,
    );
  });

  test('skipSilence jumps across gaps larger than threshold', () {
    // 500ms gap between seg 1 (2000) and seg 2 (2500) -> do not skip
    expect(
      RecorderController.precisionSeekTargetMs(
        posMs: 2250,
        segments: segments,
        skipSilence: true,
      ),
      isNull,
    );
    // 3000ms gap between seg 2 (4000) and seg 3 (7000) -> skip to 7000
    expect(
      RecorderController.precisionSeekTargetMs(
        posMs: 4500,
        segments: segments,
        skipSilence: true,
      ),
      7000,
    );
  });
}
