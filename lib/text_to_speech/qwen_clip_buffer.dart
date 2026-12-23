import 'dart:typed_data';

import 'package:wav/wav.dart';

import '../utils/audio_peaks.dart';

/// Lives in the synthesis isolate. Only complete clips cross the isolate
/// boundary. The demo needs peaks, whereas the agent also consumes PCM.
class QwenClipBuffer {
  QwenClipBuffer(this.directory, {required this.waveformOnly});
  final String directory;
  final bool waveformOnly;
  final _samples = <double>[];
  int _rate = 0, _channels = 0;
  bool _first = true;
  bool _flushing = false;
  int _index = 0;

  void reset() {
    _samples.clear();
    _first = true;
    _flushing = false;
  }

  Future<Map<String, dynamic>> append(
    List<double> samples,
    int rate,
    int channels, {
    required bool more,
    required bool flush,
  }) async {
    if (flush) _flushing = true;
    if (samples.isNotEmpty) {
      if (rate <= 0 || channels <= 0 || samples.length % channels != 0) {
        throw StateError('Invalid Qwen3-TTS audio format');
      }
      if (_samples.isNotEmpty && (_rate != rate || _channels != channels)) {
        throw StateError('Qwen3-TTS format changed within a clip');
      }
      _rate = rate;
      _channels = channels;
      _samples.addAll(samples);
    }
    final end = _flushing && !more;
    if (end) _flushing = false;
    if (_samples.isEmpty ||
        (!end && _samples.length < _rate * _channels * (_first ? 0.32 : 1.2))) {
      return {'more': more};
    }
    final pcm = Float64List.fromList(_samples);
    _samples.clear();
    _first = false;
    final path = '$directory/qwen-${_index++}.wav';
    final tracks = _channels == 1
        ? [pcm]
        : List.generate(_channels, (c) {
            final track = Float64List(pcm.length ~/ _channels);
            for (int i = 0; i < track.length; i++) {
              track[i] = pcm[i * _channels + c];
            }
            return track;
          });
    final peaks = waveformOnly ? audioPeaks(pcm, _rate * _channels) : null;
    await Wav(tracks, _rate, WavFormat.pcm16bit).writeFile(path);
    return {
      'more': more,
      'file': path,
      'rate': _rate,
      'channels': _channels,
      if (peaks != null) 'peaks': peaks else 'pcm': pcm,
    };
  }
}
