import 'dart:async';
import 'dart:io';
import 'package:flutter/scheduler.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:audioplayers/audioplayers.dart';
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

class _QwenState extends State<QwenStreamPage>
    with SingleTickerProviderStateMixin {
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
  final sent = StringBuffer();
  final transcriptScroll = ScrollController();
  late final Ticker _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_tick);
  }

  // Advance by elapsed playback time even when platform position events
  // arrive in bursts. Never replay a peak after a missed frame.
  void _tick(Duration elapsed) {
    final end = elapsed.inMilliseconds ~/ 10;
    if (end <= _shown) return;
    // A slow next utterance leaves real silence. Keep the timeline moving
    // without repeating the last amplitude or allocating a long catch-up list.
    final count = (end - _shown).clamp(0, WaveformController.blockCount);
    waveform.push(
      List<double>.generate(count, (i) {
        final index = end - count + i;
        return index < _peaks.length ? _peaks[index] : 0.0;
      }),
    );
    _shown = end;
  }

  List<double> _peaks = const [];
  int _shown = 0;
  Completer<void>? _playing;

  Future<void> _play(AudioPlayer player, VoiceAgentAudio clip) async {
    final done = _playing = Completer<void>();
    final completion = player.onPlayerComplete.listen((_) {
      if (!done.isCompleted) done.complete();
    });
    try {
      await player.resume();
      if (!mounted || stopped) return;
      _ticker.stop();
      _shown = 0;
      _peaks = clip.peaks!;
      _ticker.start();
      await done.future;
      if (mounted && !stopped && _shown < _peaks.length) {
        waveform.push(_peaks.sublist(_shown));
        _shown = _peaks.length;
      }
    } finally {
      _playing = null;
      await completion.cancel();
      if (stopped) await player.release();
      final file = File(clip.file!);
      if (await file.exists()) await file.delete();
    }
  }

  bool stopped = false;

  void stop() {
    stopped = true;
    _ticker.stop();
    if (_playing?.isCompleted == false) _playing!.complete();
    session.setStatus('停止中');
  }

  void start() {
    final text = input.text;
    if (session.processing || text.trim().isEmpty) return;
    stopped = false;
    waveform.clear();
    setState(sent.clear);
    session.run(() => run(text)).whenComplete(session.clearStatus);
  }

  Future<void> run(String text) async {
    if (stopped) return;
    final env = selectedEnvId;
    final files = qwenFiles(env == speechQnnEnvId ? voiceQnnSoc! : null);
    for (int i = 0; i < files.length; i += 2) {
      if (stopped || !await session.downloadModelList(files.sublist(i, i + 2)))
        return;
    }
    if (stopped) return;
    final reference = await rootBundle.load('assets/reference_audio_girl.wav');
    final cache = await (await getTemporaryDirectory()).createTemp(
      'qwen-stream-',
    );
    final worker = VoiceAgentWorker();
    // Prepare the next source while the current clip is still playing.
    final players = List.generate(
      2,
      (_) => AudioPlayer()..positionUpdater = null,
    );
    var index = 0;
    Future<void> playback = Future.value();
    Object? failure;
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
        'playbackDir': cache.path,
        'waveformOnly': true,
      });
      started = true;
      session.clearStatus();
      await for (final audio in qwenAudio(
        worker,
        text,
        stopped: () => stopped,
        onDelta: (delta) {
          sent.write(delta);
          if (!mounted) return;
          setState(() {});
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && transcriptScroll.hasClients) {
              transcriptScroll.jumpTo(
                transcriptScroll.position.maxScrollExtent,
              );
            }
          });
        },
        delay: const Duration(milliseconds: 100),
      )) {
        final next = players[index++ % players.length];
        await next.setSource(DeviceFileSource(audio.file!));
        await playback;
        if (stopped) break;
        playback = _play(next, audio).catchError((Object e) {
          if (!stopped) {
            failure = e;
            stop();
          }
        });
      }
      await playback;
      if (failure != null) throw failure!;
    } finally {
      try {
        if (started) await worker.call('qwenEnd');
      } finally {
        await worker.close();
        if (_playing?.isCompleted == false) _playing!.complete();
        await playback;
        if (mounted) _ticker.stop();
        await Future.wait(players.map((player) => player.dispose()));
        await cache.delete(recursive: true);
      }
    }
  }

  @override
  void dispose() {
    stop();
    _ticker.dispose();
    transcriptScroll.dispose();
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
                if (busy && sent.isNotEmpty)
                  Container(
                    width: double.infinity,
                    constraints: const BoxConstraints(maxHeight: 140),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Theme.of(
                        context,
                      ).colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: SingleChildScrollView(
                      controller: transcriptScroll,
                      child: SelectableText(sent.toString()),
                    ),
                  ),
                if (!busy) ...[
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      for (final preset in presets.entries)
                        ActionChip(
                          label: Text(preset.key),
                          onPressed: () => input.text = preset.value,
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: input,
                    minLines: 2,
                    maxLines: 5,
                    decoration: const InputDecoration(
                      labelText: 'Text to speak',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ],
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
