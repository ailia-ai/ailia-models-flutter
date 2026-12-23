import 'package:flutter_test/flutter_test.dart';
import 'package:ailia_models_flutter/model_catalog.dart';
import 'package:ailia_models_flutter/voice_agent/voice_agent_audio.dart';
import 'package:ailia_models_flutter/voice_agent/voice_agent_worker.dart';
import 'package:ailia_models_flutter/text_to_speech/qwen_stream.dart';
import 'package:ailia_models_flutter/text_to_speech/text_to_speech.dart';

class ChunkWorker extends VoiceAgentWorker {
  final deltas = <String>[];
  int flushes = 0;
  @override
  Future<dynamic> call(
    String method, [
    Map<String, dynamic> args = const {},
  ]) async {
    expect(method, 'qwenCompute');
    if (args['delta'] != null) deltas.add(args['delta']);
    final flush = args['flush'] == true;
    if (flush) flushes++;
    return {
      'more': flush,
      'pcm': args.containsKey('delta') ? <double>[] : List.filled(500, 0.1),
      'rate': 1000,
      'channels': 1,
    };
  }
}

void main() {
  test('Qwen follows the GPT-SoVITS group', () {
    final index = modelCatalog.indexWhere((m) => m.id == 'qwen3-tts');
    expect(modelCatalog[index - 1].id, 'gpt-sovits-v2pro-ja');
  });
  test('sent text matches SDK deltas and every flush drains PCM', () async {
    final worker = ChunkWorker();
    final sent = StringBuffer();
    const text = 'こんにちは。次の文章を読み上げます。';
    final clips = await qwenAudio(
      worker,
      text,
      stopped: () => false,
      onDelta: sent.write,
    ).toList();
    expect(sent.toString(), text);
    expect(worker.deltas.join(), text);
    expect(worker.flushes, 2);
    expect(clips.expand((a) => a.pcm), hasLength(2000));
  });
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
