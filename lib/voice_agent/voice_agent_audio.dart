import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:wav/wav.dart';

import '../utils/pcm_output.dart';
import 'voice_agent_config.dart';
import 'voice_agent_text.dart';
import 'voice_agent_worker.dart';

class VoiceAgentAudio {
  VoiceAgentAudio(this.pcm, this.sampleRate, this.channels);
  factory VoiceAgentAudio.fromMap(Map value) {
    final samples = value['pcm'] as List?;
    return VoiceAgentAudio(
      samples is Float64List
          ? samples
          : Float64List.fromList(samples?.cast<double>() ?? const []),
      value['rate'] as int,
      value['channels'] as int,
    );
  }
  final Float64List pcm;
  final int sampleRate;
  final int channels;
}

/// The SDK owns sentence boundaries. Flush only once at end of input.
Stream<VoiceAgentAudio> qwenAudio(
  VoiceAgentWorker worker,
  Stream<String> deltas, {
  required bool Function() stopped,
  void Function(String)? onDelta,
  Duration delay = Duration.zero,
}) async* {
  Stream<VoiceAgentAudio> drain(Map<String, dynamic> args) async* {
    while (!stopped()) {
      final result = await worker.call('qwenCompute', args) as Map;
      if (stopped()) return;
      if ((result['pcm'] as List?)?.isNotEmpty == true) {
        yield VoiceAgentAudio.fromMap(result);
      }
      if (result['more'] != true) break;
      args = {};
    }
  }

  var sent = false;
  await for (final delta in deltas) {
    if (stopped()) return;
    if (delta.isEmpty) continue;
    if (sent && delay > Duration.zero) {
      await Future<void>.delayed(delay);
      if (stopped()) return;
    }
    onDelta?.call(delta);
    sent = true;
    yield* drain({'delta': delta});
  }
  if (sent && !stopped()) yield* drain({'flush': true});
}

class VoiceAgentPlayer {
  VoiceAgentPlayer() {
    _player.positionUpdater = TimerPositionUpdater(
      interval: const Duration(milliseconds: 40),
      getPosition: _player.getCurrentPosition,
    );
  }
  final _player = AudioPlayer();
  Completer<void>? _playback;
  int _generation = 0;
  PcmOutput? _output;

  Future<void> stream(
    VoiceAgentAudio audio,
    void Function(List<double>) waveform,
  ) async {
    final output = _output ??= PcmOutput(
      onPlayed: (pcm, rate, channels) {
        waveform(pcm);
      },
    );
    await output.add(audio.pcm, audio.sampleRate, audio.channels);
  }

  Future<void> finishStream() async {
    final output = _output;
    if (output == null) return;
    try {
      await output.finish();
    } finally {
      await output.close();
      if (identical(_output, output)) _output = null;
    }
  }

  Future<void> play(
    VoiceAgentAudio audio,
    Directory cache,
    void Function(List<double>) waveform,
  ) async {
    final generation = _generation;
    final file = File('${cache.path}/playback.wav');
    final count = audio.pcm.length ~/ audio.channels;
    final channels = List.generate(
      audio.channels,
      (channel) => Float64List.fromList([
        for (var i = 0; i < count; i++) audio.pcm[i * audio.channels + channel],
      ]),
    );
    await Wav(
      channels,
      audio.sampleRate,
      WavFormat.pcm16bit,
    ).writeFile(file.path);
    if (generation != _generation) throw const VoiceAgentCancelled();
    final done = Completer<void>();
    _playback = done;
    final completion = _player.onPlayerComplete.listen((_) {
      if (!done.isCompleted) done.complete();
    });
    final position = _player.onPositionChanged.listen((time) {
      final start =
          (time.inMicroseconds * audio.sampleRate ~/ 1000000) * audio.channels;
      if (start < audio.pcm.length) {
        waveform(
          audio.pcm.sublist(
            start,
            min(
              audio.pcm.length,
              start + audio.sampleRate ~/ 20 * audio.channels,
            ),
          ),
        );
      }
    });
    try {
      await _player.play(DeviceFileSource(file.path));
      if (generation != _generation) {
        await _player.stop();
        throw const VoiceAgentCancelled();
      }
      await done.future;
    } finally {
      _playback = null;
      await completion.cancel();
      await position.cancel();
      waveform(const []);
      if (await file.exists()) await file.delete();
    }
  }

  Future<void> stop() async {
    ++_generation;
    final output = _output;
    _output = null;
    await output?.close();
    await _player.stop();
    if (_playback != null && !_playback!.isCompleted) _playback!.complete();
  }

  Future<void> dispose() async {
    await stop();
    await _player.dispose();
  }
}

/// LLM events only enqueue text. Synthesis and playback run independently, with
/// at most two finished PCM clips waiting. Playback starts with the first clip,
/// while the LLM may still be generating.
class VoiceAgentSpeechQueue {
  VoiceAgentSpeechQueue({
    required this.worker,
    this.useQwen = false,
    required this.open,
    required this.play,
    required this.stopPlayback,
    this.finishPlayback,
  }) {
    // Both tasks catch their own errors immediately, even while Gemma is busy.
    _producer = _produce();
    _consumer = _consume();
  }
  final VoiceAgentWorker worker;
  final bool useQwen;
  final Future<void> Function() open;
  final Future<void> Function(VoiceAgentAudio) play;
  final Future<void> Function() stopPlayback;
  final Future<void> Function()? finishPlayback;
  final _text = VoiceAgentSpeechText();
  int _sentLength = 0;
  final _phrases = StreamController<String>();
  final _clips = StreamController<VoiceAgentAudio>();
  final _waiting = <Completer<void>>[];
  late final Future<void> _producer;
  late final Future<void> _consumer;
  Object? _error;
  bool _stopped = false;
  bool _finished = false;
  int _queuedClips = 0;

  void update(String text, {required bool complete}) {
    if (_stopped || _finished) return;
    if (useQwen) {
      // LLM events contain the cumulative safe preview, including punctuation.
      if (text.length > _sentLength) {
        _phrases.add(text.substring(_sentLength));
        _sentLength = text.length;
      }
      return;
    }
    for (final phrase in _text.update(text, complete: complete)) {
      _phrases.add(phrase);
    }
  }

  void _wake() {
    for (final waiter in _waiting) {
      if (!waiter.isCompleted) waiter.complete();
    }
    _waiting.clear();
  }

  void _failed(Object error) {
    _error ??= error;
    _stopped = true;
    _wake();
    unawaited(_phrases.close());
  }

  Future<void> _waitForSpace() async {
    while (_queuedClips >= 2 && !_stopped) {
      final space = Completer<void>();
      _waiting.add(space);
      await space.future;
    }
  }

  Future<void> _produce() async {
    var listening = false;
    try {
      await open();
      listening = true;
      if (useQwen) {
        await for (final clip in qwenAudio(
          worker,
          _phrases.stream,
          stopped: () => _stopped,
        )) {
          await _waitForSpace();
          if (_stopped) break;
          _queuedClips++;
          _clips.add(clip);
        }
        return;
      }
      await for (final phrase in _phrases.stream) {
        if (_stopped) break;
        await _waitForSpace();
        if (_stopped) break;
        final audio = await worker.call('synthesize', {'text': phrase});
        if (_stopped) break;
        _queuedClips++;
        _clips.add(VoiceAgentAudio.fromMap(audio as Map));
      }
    } catch (error) {
      _failed(error);
    } finally {
      if (useQwen && listening) {
        try {
          await worker.call('qwenEnd');
        } catch (error) {
          _failed(error);
        }
      }
      // A failed open must still have a listener to let close() complete.
      if (!listening) {
        unawaited(_phrases.stream.drain<void>());
      }
      await _clips.close();
    }
  }

  Future<void> _consume() async {
    try {
      await for (final clip in _clips.stream) {
        _queuedClips--;
        _wake();
        if (!_stopped) await play(clip);
      }
    } catch (error) {
      _failed(error);
    }
  }

  Future<void> finish() async {
    _finished = true;
    unawaited(_phrases.close());
    await Future.wait([_producer, _consumer]);
    if (_error != null) throw _error!;
    if (!_stopped) await finishPlayback?.call();
    if (_stopped) throw const VoiceAgentCancelled();
  }

  Future<void> close() async {
    _stopped = true;
    worker.cancel();
    unawaited(_phrases.close());
    _wake();
    await stopPlayback();
    await Future.wait([_producer, _consumer]);
    // The voice model stays open for the next turn; the worker's close
    // releases it when the session ends.
  }
}
