import 'dart:async';
import 'dart:typed_data';
import 'package:ailia_models_flutter/voice_agent/voice_agent_speech_turn.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('one mic subscription spans turns without buffering playback', () async {
    var opens = 0, closes = 0;
    final source = StreamController<Uint8List>(
      sync: true,
      onListen: () {
        opens++;
      },
      onCancel: () {
        closes++;
      },
    );
    final waveform = <double>[];
    final mic = VoiceAgentMicSession(source.stream, waveform.addAll);
    final first = mic.begin().expand((p) => p).toList();
    source.add(Uint8List.fromList([1, 0, 2]));
    source.add(Uint8List.fromList([0, 3]));
    mic.end();
    expect(await first, [1 / 32768, 2 / 32768]);
    expect(closes, 0);
    source.add(Uint8List.fromList([0, 4, 0, 5]));
    final second = mic.begin().expand((p) => p).toList();
    source.add(Uint8List.fromList([0, 6, 0]));
    mic.end();
    expect(await second, [6 / 32768]);
    expect(waveform, [1 / 32768, 2 / 32768, 6 / 32768]);
    expect(opens, 1);
    expect(closes, 0);
    await mic.close();
    expect(closes, 1);
    await source.close();
  });
  test(
    'mic disconnect between turns does not leave a silent listener',
    () async {
      final source = StreamController<Uint8List>();
      final mic = VoiceAgentMicSession(source.stream, (_) {});
      await source.close();
      expect(mic.begin, throwsStateError);
      await mic.close();
    },
  );
}
