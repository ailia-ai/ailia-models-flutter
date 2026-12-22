import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:wav/wav.dart';
import 'package:ailia_models_flutter/voice_agent/voice_agent_worker.dart';
import 'package:ailia_models_flutter/screens/demo/qwen_stream_page.dart';

void main() {
  final dir = Platform.environment['AILIA_QWEN_DIR'];
  final package = Platform.environment['AILIA_QWEN_PACKAGE'];
  test(
    'Qwen3-TTS emits PCM before the final input and drains the stream',
    () async {
      final worker = VoiceAgentWorker();
      await worker.start();
      addTearDown(worker.close);
      final wav = Wav.read(
        File('assets/reference_audio_girl.wav').readAsBytesSync(),
      );
      await worker.call('qwenStart', {
        'paths': [
          '$dir/qwen3_tts_encoder_0.6B.onnx',
          '$dir/vocab.json',
          '$dir/merges.txt',
          package,
        ],
        'env': 0,
        'rate': wav.samplesPerSecond,
        'channels': wav.channels.length,
        'reference': [
          for (int i = 0; i < wav.channels.first.length; i++)
            for (final c in wav.channels) c[i],
        ],
      });
      int samples = 0;
      Future<void> drain(Map<String, dynamic> args) async {
        while (true) {
          final result = await worker.call('qwenCompute', args);
          samples += (result['pcm'] as List).length;
          if (result['more'] != true) break;
          args = {};
        }
      }

      int before = 0;
      for (final sentence in utterances(
        '今日は音声のストリーミングを試しています。次の文章を続けて読み上げます。',
      )) {
        before = samples;
        for (final delta in textDeltas(sentence)) {
          await drain({'delta': delta});
        }
        await drain({'flush': true});
      }
      await worker.call('qwenEnd');
      print('PCM samples before the final input $before, total $samples');
      expect(before, greaterThan(0));
      expect(samples, greaterThan(before));
    },
    skip: dir == null || package == null,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
