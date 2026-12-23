import 'dart:io';
import 'dart:async';
import 'package:ailia_models_flutter/voice_agent/voice_agent_audio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ailia_models_flutter/voice_agent/voice_agent_worker.dart';
import 'package:ailia_models_flutter/text_to_speech/qwen_stream.dart';

void main() {
  final dir = Platform.environment['AILIA_QWEN_DIR'];
  final package = Platform.environment['AILIA_QWEN_PACKAGE'];
  test(
    'Qwen3-TTS emits PCM before the final flush and drains the stream',
    () async {
      final worker = VoiceAgentWorker();
      await worker.start();
      addTearDown(worker.close);
      await worker.call('qwenStart', {
        'paths': [
          '$dir/qwen3_tts_encoder_0.6B.onnx',
          '$dir/vocab.json',
          '$dir/merges.txt',
          package,
        ],
        'env': 0,
        'referenceWav': File(
          'assets/reference_audio_girl.wav',
        ).readAsBytesSync(),
      });
      int samples = 0;
      Future<void> drain(Map<String, dynamic> args) async {
        while (true) {
          final result = await worker.call('qwenCompute', args);
          final pcm = result['pcm'] as List;
          if (pcm.isNotEmpty) {
            expect(result['rate'], greaterThan(0));
            expect(pcm.length % (result['channels'] as int), 0);
            samples += pcm.length;
          }
          if (result['more'] != true) break;
          args = {};
        }
      }

      // The SDK may buffer several short sentences before generating PCM.
      const preview =
          '今日は音声のストリーミングを試しています。次の文章を続けて読み上げます。'
          '長い文章を少しずつ入力すると、最後の入力を待たずに音声の再生を開始できます。'
          '例えば、移動中にニュースを聞いたり、観光案内を聞いたりできます。';
      for (final delta in textDeltas(preview)) {
        await drain({'delta': delta});
      }
      final before = samples;
      await drain({'delta': 'これで終わります。'});
      await drain({'flush': true});
      await worker.call('qwenEnd');
      printOnFailure(
        'PCM samples before the final flush $before, total $samples',
      );
      expect(before, greaterThan(0));
      expect(samples, greaterThan(before));

      // Reuse the open model on a new turn, before the LLM finishes its answer.
      final played = Completer<void>();
      var clips = 0;
      final queue = VoiceAgentSpeechQueue(
        worker: worker,
        useQwen: true,
        open: () async {
          await worker.call('qwenStart');
        },
        play: (audio) async {
          expect(audio.pcm, isNotEmpty);
          clips++;
          if (!played.isCompleted) played.complete();
        },
        stopPlayback: () async {},
      );
      try {
        queue.update(preview, complete: false);
        await played.future.timeout(const Duration(seconds: 45));
        final early = clips;
        queue.update('$previewこれで終わります。', complete: true);
        await queue.finish();
        expect(clips, greaterThan(early));
        printOnFailure('Voice Agent Qwen3-TTS clips: $clips');
      } finally {
        await queue.close();
      }
    },
    skip: dir == null || package == null,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
