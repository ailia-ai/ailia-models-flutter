import 'dart:io';
import 'dart:async';
import 'package:ailia_models_flutter/voice_agent/voice_agent_audio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wav/wav.dart';
import 'package:ailia_models_flutter/voice_agent/voice_agent_worker.dart';
import 'package:ailia_models_flutter/text_to_speech/qwen_stream.dart';

void main() {
  final dir = Platform.environment['AILIA_QWEN_DIR'];
  final package = Platform.environment['AILIA_QWEN_PACKAGE'];
  test(
    'Qwen3-TTS emits PCM before the final input and drains the stream',
    () async {
      final worker = VoiceAgentWorker();
      await worker.start();
      addTearDown(worker.close);
      final cache = await Directory.systemTemp.createTemp('qwen-native-');
      addTearDown(() => cache.delete(recursive: true));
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
        'playbackDir': cache.path,
      });
      int samples = 0;
      Future<void> drain(Map<String, dynamic> args) async {
        while (true) {
          final result = await worker.call('qwenCompute', args);
          if (result['file'] != null) {
            final wav = await Wav.readFile(result['file']);
            final count = wav.channels.first.length * wav.channels.length;
            expect(result['pcm'], hasLength(count));
            samples += count;
          }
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
          expect(File(audio.file!).existsSync(), isTrue);
          clips++;
          if (!played.isCompleted) played.complete();
        },
        stopPlayback: () async {},
      );
      try {
        queue.update('今日はいい天気です。次', complete: false);
        await played.future.timeout(const Duration(seconds: 45));
        final early = clips;
        queue.update('今日はいい天気です。次の駅で降ります。', complete: true);
        await queue.finish();
        expect(clips, greaterThan(early));
        print('Voice Agent Qwen3-TTS clips: $clips');
      } finally {
        await queue.close();
      }
    },
    skip: dir == null || package == null,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
