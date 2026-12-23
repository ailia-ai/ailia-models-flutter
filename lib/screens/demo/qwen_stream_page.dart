import 'dart:async';
import '../../utils/pcm_output.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../model_catalog.dart';
import '../../utils/download_model.dart';
import '../../utils/qnn_env.dart';
import '../../voice_agent/voice_agent_worker.dart';
import '../../voice_agent/voice_agent_audio.dart';
import 'demo_session.dart';
import 'waveform_view.dart';
import '../../text_to_speech/qwen_stream.dart';

class QwenStreamPage extends StatefulWidget {
  const QwenStreamPage(this.model, {super.key});
  final ModelInfo model;
  @override
  State<QwenStreamPage> createState() => _QwenState();
}

class _QwenState extends State<QwenStreamPage> {
  final session = DemoSession();
  static const presets = {
    'ailia Voice の紹介':
        'こんにちは。アイリアボイスは、文章を自然な声で読み上げる音声合成エンジンです。パソコンやスマートフォンの中で音声を作るので、モデルをダウンロードしておけば、インターネットにつながっていない場所でも使えます。たとえば、旅先で観光案内を聞いたり、移動中に長い記事を耳で楽しんだりできます。',
    '車内放送': 'ご乗車ありがとうございます。次は、鎌倉です。お降りの際は、足元にご注意ください。',
    '物語':
        '夜明けの港には、まだ誰もいませんでした。小さな船が一隻、朝もやの中から姿を現しました。船の先には、赤いマフラーを巻いた猫が座っています。猫は私を見つけると、まるでずっと待っていたかのように、ゆっくりと片手を上げました。',
  };
  final input = TextEditingController(text: presets.values.first);
  final waveform = WaveformController();
  final transcript = TextEditingController();
  final transcriptScroll = ScrollController();
  PcmOutput? _output;
  bool stopped = false;

  void stop() {
    stopped = true;
    unawaited(_output?.close());
    session.setStatus('停止中');
  }

  void start() {
    final text = input.text;
    if (session.processing || text.trim().isEmpty) return;
    stopped = false;
    waveform.clear();
    FocusScope.of(context).unfocus();
    transcript.clear();
    session.run(() => run(text)).whenComplete(session.clearStatus);
  }

  Future<void> run(String text) async {
    if (stopped) return;
    final env = selectedEnvId;
    final files = qwenFiles(env == speechQnnEnvId ? voiceQnnSoc! : null);
    for (int i = 0; i < files.length; i += 2) {
      if (stopped ||
          !await session.downloadModelList(files.sublist(i, i + 2))) {
        return;
      }
    }
    if (stopped) return;
    final reference = await rootBundle.load('assets/reference_audio_girl.wav');
    if (stopped) return;
    final worker = VoiceAgentWorker();
    final output = _output = PcmOutput(
      onPlayed: (pcm, rate, channels) {
        if (mounted && !stopped) {
          waveform.push(WaveformController.peakBlocks(pcm, rate * channels));
        }
      },
    );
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
        'referenceWav': reference.buffer.asUint8List(
          reference.offsetInBytes,
          reference.lengthInBytes,
        ),
      });
      started = true;
      session.clearStatus();
      await for (final audio in qwenAudio(
        worker,
        Stream.fromIterable(textDeltas(text)),
        stopped: () => stopped,
        onDelta: (delta) {
          if (!mounted || stopped) return;
          transcript.text += delta;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && session.processing && transcriptScroll.hasClients) {
              transcriptScroll.jumpTo(
                transcriptScroll.position.maxScrollExtent,
              );
            }
          });
        },
        delay: const Duration(milliseconds: 100),
      )) {
        await output.add(audio.pcm, audio.sampleRate, audio.channels);
      }
      await output.finish();
    } finally {
      _output = null;
      await output.close();
      try {
        if (started) await worker.call('qwenEnd');
      } finally {
        await worker.close();
      }
    }
  }

  @override
  void dispose() {
    stop();
    transcriptScroll.dispose();
    transcript.dispose();
    waveform.dispose();
    input.dispose();
    session.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => DemoPageScaffold(
    model: widget.model,
    session: session,
    children: [
      WaveformView(controller: waveform, showWhenEmpty: true),
      DemoPanel(
        margin: const EdgeInsets.only(top: 16),
        child: ListenableBuilder(
          listenable: session,
          builder: (context, child) {
            final busy = session.processing;
            return Column(
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final preset in presets.entries)
                      ActionChip(
                        label: Text(preset.key),
                        onPressed: busy
                            ? null
                            : () => input.text = preset.value,
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                // Keep the editable semantics node mounted across Run/Stop.
                TextField(
                  controller: busy ? transcript : input,
                  scrollController: busy ? transcriptScroll : null,
                  readOnly: busy,
                  minLines: 2,
                  maxLines: 5,
                  decoration: InputDecoration(
                    labelText: busy ? 'Sent text' : 'Text to speak',
                    border: const OutlineInputBorder(),
                  ),
                ),
                DemoRunButton(
                  session: session,
                  stopMode: busy,
                  onPressed: busy ? stop : start,
                ),
              ],
            );
          },
        ),
      ),
    ],
  );
}
