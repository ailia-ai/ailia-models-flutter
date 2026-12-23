import 'dart:async';
import 'dart:typed_data';

/// One decoder per mic stream. Preserve every complete PCM16 sample even
/// when a platform buffer splits a sample or playback just finished.
class VoiceAgentMicInput {
  int? _pendingByte;
  bool _skipHighByte = false;

  void discard(int byteCount) {
    // A sample spanning an inactive interval must not enter the next turn.
    final hadLowByte = _skipHighByte || _pendingByte != null;
    _skipHighByte = hadLowByte != byteCount.isOdd;
    _pendingByte = null;
  }

  Float64List decode(Uint8List bytes) {
    if (_skipHighByte && bytes.isNotEmpty) {
      bytes = Uint8List.sublistView(bytes, 1);
      _skipHighByte = false;
    }
    final all = _pendingByte == null
        ? bytes
        : Uint8List.fromList([_pendingByte!, ...bytes]);
    _pendingByte = all.length.isOdd ? all.last : null;
    final data = ByteData.sublistView(all);
    final pcm = Float64List(all.length ~/ 2);
    for (var i = 0; i < pcm.length; i++) {
      pcm[i] = data.getInt16(i * 2, Endian.little) / 32768;
    }
    return pcm;
  }
}

/// Keep one subscription alive, but never queue the agent's playback for
/// the next Whisper turn. Pausing the subscription would buffer those bytes.
class VoiceAgentMicSession {
  VoiceAgentMicSession(Stream<Uint8List> source, this.onAudio) {
    _subscription = source.listen(
      _receive,
      onError: _fail,
      onDone: () {
        _fail(StateError('マイクの入力が終了しました'));
      },
    );
  }

  final void Function(Float64List) onAudio;
  late final StreamSubscription<Uint8List> _subscription;
  final _decoder = VoiceAgentMicInput();
  StreamController<Float64List>? _turn;
  Object? _failure;

  Stream<Float64List> begin() {
    if (_failure != null) throw _failure!;
    if (_turn != null) throw StateError('マイク入力は開始済みです');
    final turn = _turn = StreamController<Float64List>();
    return turn.stream;
  }

  void _receive(Uint8List bytes) {
    final turn = _turn;
    if (turn == null) {
      _decoder.discard(bytes.length);
      return;
    }
    final pcm = _decoder.decode(bytes);
    if (pcm.isEmpty) return;
    turn.add(pcm);
    onAudio(pcm);
  }

  void _fail(Object error) {
    _failure ??= error;
    _turn?.addError(error);
    end();
  }

  void end() {
    final turn = _turn;
    _turn = null;
    if (turn != null) {
      _decoder.discard(0);
      unawaited(turn.close());
    }
  }

  Future<void> close() async {
    end();
    await _subscription.cancel();
  }
}

abstract interface class VoiceAgentSpeechEngine {
  void push(List<double> audio, int sampleRate, int channels);
  bool get buffered;
  void finalize();
  List<String> transcribe();
  bool get complete;
  void reset();
}

/// Non-LIVE Silero protocol: first VadBuffered → finalize → drain → Complete → reset.
class VoiceAgentSpeechTurn {
  VoiceAgentSpeechTurn(this.engine);
  final VoiceAgentSpeechEngine engine;
  bool _finalized = false;

  bool push(List<double> audio, int sampleRate, {int channels = 1}) {
    if (_finalized) throw StateError('確定済みの音声入力に追加できません');
    engine.push(audio, sampleRate, channels);
    return engine.buffered;
  }

  /// [onText] receives the text recognized so far after each transcribe,
  /// before the remaining drain and reset, so the display can replace the
  /// empty intermediate text without waiting for the turn to close.
  List<String> finish(
    void Function() checkActive, {
    void Function(List<String> lines)? onText,
  }) {
    if (_finalized) throw StateError('音声入力はすでに確定しています');
    checkActive();
    _finalized = true;
    engine.finalize();
    final lines = <String>[];
    while (engine.buffered) {
      checkActive();
      lines.addAll(engine.transcribe());
      onText?.call(List.unmodifiable(lines));
    }
    if (!engine.complete) throw StateError('音声認識が完了状態になりませんでした');
    engine.reset();
    _finalized = false;
    return lines;
  }
}
