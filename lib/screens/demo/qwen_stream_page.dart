import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:wav/wav.dart';
import '../../model_catalog.dart';
import '../../utils/download_model.dart';
import '../../utils/qnn_env.dart';
import '../../voice_agent/voice_agent_worker.dart';
import '../../voice_agent/voice_agent_audio.dart';
import 'demo_session.dart';

List<String> qwenFiles(String? soc) {
  const folder = 'qwen3-tts-streaming';
  const qnn = '$folder/qnn/v1.7.0';
  if (soc != null && !voiceQnnSocs.contains(soc)) throw UnsupportedError(soc);
  return [
    folder,
    '$folder/qwen3_tts_encoder_0.6B.onnx',
    'qwen3-tts',
    'qwen3-tts/vocab.json',
    'qwen3-tts',
    'qwen3-tts/merges.txt',
    if (soc != null) ...[
      qnn,
      '$qnn/qwen3_tts_0.6B_${soc}_int16.qnn',
    ] else
      for (final part in [
        'prompt',
        'codec_embedding',
        'talker',
        'code_predictor',
        'decoder_window',
      ]) ...[
        folder,
        '$folder/qwen3_tts_${part}_0.6B${part == 'talker' ? '_static' : ''}_fp16.onnx',
      ],
  ];
}

// Short inputs can yield no audio until the SDK receives an utterance boundary.
Iterable<String> utterances(String text) sync* {
  final buffer = StringBuffer();
  int count = 0;
  for (final char in text.characters) {
    buffer.write(char);
    count++;
    if (count >= 80 || '。！？!?\n'.contains(char)) {
      if (buffer.toString().trim().isNotEmpty) yield buffer.toString();
      buffer.clear();
      count = 0;
    }
  }
  if (buffer.toString().trim().isNotEmpty) yield buffer.toString();
}

Iterable<String> textDeltas(String text) sync* {
  final chars = text.characters;
  for (var rest = chars; rest.isNotEmpty; rest = rest.skip(8)) {
    yield rest.take(8).toString();
  }
}

class QwenStreamPage extends StatefulWidget {
  const QwenStreamPage(this.model, {super.key});
  final ModelInfo model;
  @override
  State<QwenStreamPage> createState() => _QwenState();
}

class _QwenState extends State<QwenStreamPage> {
  final session = DemoSession();
  final input = TextEditingController(
    text: 'こんにちは。今日は、音声のストリーミングを試しています。読み上げている途中でも、次の文章を追加できます。',
  );
  StreamController<String>? feed;
  VoiceAgentPlayer? player;
  bool stopped = false;
  bool get accepting => feed != null && !feed!.isClosed;

  void send() {
    if (input.text.trim().isEmpty) return;
    feed!.add(input.text);
    input.clear();
  }

  void stop() {
    stopped = true;
    feed?.close();
    player?.stop();
    session.setStatus('停止中');
  }

  void start(bool auto) {
    stopped = false;
    feed = StreamController<String>();
    send();
    if (auto) feed!.close();
    session.run(run).whenComplete(() {
      feed?.close();
      feed = null;
      session.clearStatus();
    });
  }

  Future<void> run() async {
    if (stopped) return;
    final env = selectedEnvId;
    final files = qwenFiles(env == speechQnnEnvId ? voiceQnnSoc! : null);
    for (int i = 0; i < files.length; i += 2) {
      if (stopped || !await session.downloadModelList(files.sublist(i, i + 2)))
        return;
    }
    if (stopped) return;
    final wav = Wav.read(
      (await rootBundle.load(
        'assets/reference_audio_girl.wav',
      )).buffer.asUint8List(),
    );
    final cache = await (await getTemporaryDirectory()).createTemp(
      'qwen-stream-',
    );
    final worker = VoiceAgentWorker();
    final speaker = player = VoiceAgentPlayer();
    Future<void> playback = Future.value();
    Object? failure;
    int sent = 0;
    int chunks = 0;
    bool started = false;
    try {
      session.setStatus('モデルを準備中');
      await worker.start();
      await worker.call('qwenStart', {
        'paths': [
          for (int i = 1; i < files.length; i += 2)
            await getModelPath(files[i]),
        ],
        'env': speechEngineEnvId(env),
        'reference': Float64List.fromList([
          for (int i = 0; i < wav.channels.first.length; i++)
            for (final c in wav.channels) c[i],
        ]),
        'rate': wav.samplesPerSecond,
        'channels': wav.channels.length,
      });
      started = true;
      final pcm = <double>[];
      int rate = 0, channels = 0;
      Future<void> enqueue() async {
        if (pcm.isEmpty) return;
        await playback;
        if (stopped) return;
        final audio = VoiceAgentAudio(
          Float64List.fromList(pcm),
          rate,
          channels,
        );
        pcm.clear();
        chunks++;
        playback = speaker.play(audio, cache, (_) {}).catchError((Object e) {
          if (!stopped) {
            failure = e;
            stop();
          }
        });
      }

      Future<void> compute(String? delta) async {
        var args = <String, dynamic>{
          if (delta == null) 'flush': true else 'delta': delta,
        };
        while (!stopped) {
          final result = await worker.call('qwenCompute', args) as Map;
          args = {};
          if ((result['pcm'] as List).isNotEmpty) {
            rate = result['rate'];
            channels = result['channels'];
            pcm.addAll((result['pcm'] as List).cast<double>());
            if (pcm.length >= rate * channels * (chunks == 0 ? 0.32 : 1.2))
              await enqueue();
          }
          session.setStatus('$sent 文字を送信済み · $chunks 件の音声を再生キューに追加');
          if (result['more'] != true) break;
        }
      }

      await for (final text in feed!.stream) {
        for (final sentence in utterances(text)) {
          if (stopped) break;
          for (final delta in textDeltas(sentence)) {
            if (stopped) break;
            sent += delta.characters.length;
            await compute(delta);
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
          if (stopped) break;
          await compute(null);
          await enqueue();
        }
        if (stopped) break;
      }
      await playback;
      if (failure != null) throw failure!;
      session.showResult(stopped ? '停止しました' : '読み上げ完了 · $sent 文字');
    } finally {
      try {
        if (started) await worker.call('qwenEnd');
      } finally {
        await worker.close();
        await speaker.stop();
        await playback;
        await speaker.dispose();
        player = null;
        await cache.delete(recursive: true);
      }
    }
  }

  @override
  void dispose() {
    stop();
    input.dispose();
    session.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => DemoPageScaffold(
    model: widget.model,
    session: session,
    children: [
      const Text('8文字ずつ順番に送信します。追加入力モードでは、最後に「入力終了」を押すと残りの音声を生成します。'),
      TextField(
        controller: input,
        minLines: 4,
        maxLines: 10,
        decoration: const InputDecoration(hintText: '読み上げる日本語を入力'),
      ),
      ListenableBuilder(
        listenable: session,
        builder: (_, child) => Wrap(
          spacing: 8,
          children: [
            if (!session.processing) ...[
              FilledButton(
                onPressed: () {
                  if (input.text.trim().isNotEmpty) start(true);
                },
                child: const Text('長文を自動送信'),
              ),
              OutlinedButton(
                onPressed: () => start(false),
                child: const Text('追加入力を開始'),
              ),
            ] else ...[
              if (accepting) ...[
                FilledButton(onPressed: send, child: const Text('追加送信')),
                OutlinedButton(
                  onPressed: () {
                    send();
                    feed!.close();
                    session.setStatus('入力終了');
                  },
                  child: const Text('入力終了'),
                ),
              ],
              TextButton(onPressed: stop, child: const Text('停止')),
            ],
          ],
        ),
      ),
    ],
  );
}
