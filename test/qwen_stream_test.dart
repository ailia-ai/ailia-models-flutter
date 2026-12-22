import 'package:flutter_test/flutter_test.dart';
import 'package:ailia_models_flutter/screens/demo/qwen_stream_page.dart';
import 'package:ailia_models_flutter/text_to_speech/text_to_speech.dart';

void main() {
  test('preserves long text and grapheme clusters', () {
    final text = 'こんにちは世界👩‍💻。\n' * 500;
    expect(textDeltas(text).first, 'こんにちは世界👩‍💻');
    expect(textDeltas(text).join(), text);
    expect(textDeltas(''), isEmpty);
  });
  test('selects matching voice packages and CPU auxiliaries', () {
    for (final soc in ['sc8380xp', 'qcs6490']) {
      final files = qwenFiles(soc);
      expect(files.length, 8);
      expect(
        files.last,
        'qwen3-tts-streaming/qnn/v1.7.0/qwen3_tts_0.6B_${soc}_int16.qnn',
      );
      final gpt = TextToSpeech.voiceFiles(
        TextToSpeech.MODEL_TYPE_GPT_SOVITS_V2_PRO_JA,
        soc,
      );
      expect(gpt[1], endsWith('_${soc}_int16.qnn'));
      expect(gpt[2], isNull);
      expect(gpt[4], isNull);
    }
    expect(qwenFiles(null).length, 16);
    expect(() => qwenFiles('unknown'), throwsUnsupportedError);
  });
}
