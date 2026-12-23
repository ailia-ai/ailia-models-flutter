import 'dart:async';
import 'dart:collection';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:math';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

@Native<Pointer<Void> Function(Uint32, Uint32, Uint32, Uint32, Int32)>(
  symbol: 'pcm_open',
)
external Pointer<Void> _open(
  int rate,
  int channels,
  int capacity,
  int threshold,
  int manual,
);
@Native<Void Function(Pointer<Void>)>(symbol: 'pcm_close')
external void _close(Pointer<Void> p);
@Native<Uint32 Function(Pointer<Void>, Pointer<Double>, Uint32)>(
  symbol: 'pcm_write',
  isLeaf: true,
)
external int _write(Pointer<Void> p, Pointer<Double> input, int frames);
@Native<Uint32 Function(Pointer<Void>)>(symbol: 'pcm_pending', isLeaf: true)
external int _pending(Pointer<Void> p);
@Native<Uint32 Function(Pointer<Void>)>(symbol: 'pcm_underruns', isLeaf: true)
external int _underruns(Pointer<Void> p);
@Native<Void Function(Pointer<Void>)>(symbol: 'pcm_end', isLeaf: true)
external void _end(Pointer<Void> p);
@Native<Void Function(Pointer<Void>, Pointer<Float>, Uint32)>(
  symbol: 'pcm_render_test',
)
external void _render(Pointer<Void> p, Pointer<Float> dst, int frames);

/// Single producer, native audio thread consumer. All sizes are in frames.
class PcmOutput {
  PcmOutput({this.onPlayed, this.manual = false});
  final void Function(Float64List samples, int rate, int channels)? onPlayed;
  @visibleForTesting
  final bool manual;
  Pointer<Void> _device = nullptr;
  int _rate = 0, _channels = 0, _written = 0, _shown = 0, _offset = 0;
  final _history = Queue<Float64List>();
  Timer? _timer;
  bool _closed = false;
  Future<void>? _closing;
  int get pending => _device == nullptr ? 0 : _pending(_device);
  int get underruns => _device == nullptr ? 0 : _underruns(_device);

  // Retain only unplayed samples for the waveform. Use the device read
  // cursor, so an underrun or a late UI frame cannot advance past the audio.
  void _update() {
    final block = max(1, _rate ~/ 100);
    int frames = _written - pending - _shown;
    while (frames > 0 && _history.isNotEmpty) {
      final head = _history.first;
      final available = (head.length - _offset) ~/ _channels;
      if (frames < block && frames < available) break;
      final n = frames >= available ? available : frames ~/ block * block;
      final end = _offset + n * _channels;
      final slice = Float64List.sublistView(head, _offset, end);
      _offset = end;
      if (n == available) {
        _history.removeFirst();
        _offset = 0;
      }
      _shown += n;
      frames -= n;
      onPlayed!(slice, _rate, _channels);
    }
  }

  Future<void> add(Float64List data, int rate, int channels) async {
    if (_closed || data.isEmpty) return;
    if (rate < 1000 ||
        rate > 384000 ||
        channels < 1 ||
        channels > 32 ||
        data.length % channels != 0) {
      throw ArgumentError('Invalid PCM format');
    }
    if (_device == nullptr) {
      _rate = rate;
      _channels = channels;
      final ptr = await _openDevice(rate, channels, manual);
      if (ptr == nullptr) throw StateError('音声出力デバイスを開けませんでした');
      if (_closed) {
        await _release(ptr);
        return;
      }
      _device = ptr;
      if (onPlayed != null) {
        _timer = Timer.periodic(
          const Duration(milliseconds: 16),
          (_) => _update(),
        );
      }
    }
    if (rate != _rate || channels != _channels) {
      throw StateError('PCM format changed during playback');
    }
    if (onPlayed != null) _history.add(data);
    int offset = 0;
    while (!_closed && offset < data.length) {
      final view = Float64List.sublistView(data, offset);
      final n = _write(
        _device,
        view.address,
        min(view.length ~/ channels, 4096),
      );
      if (n == 0) {
        // Backpressure only when the eight-second ring is full.
        await Future<void>.delayed(const Duration(milliseconds: 10));
      } else {
        offset += n * channels;
        _written += n;
      }
    }
  }

  Future<void> finish() async {
    if (_device == nullptr) return;
    _end(_device);
    while (!_closed && pending > 0) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    if (_closed) return;
    _update();
    // The final callback has copied its frames into the device queue.
    await Future<void>.delayed(const Duration(milliseconds: 150));
  }

  @visibleForTesting
  Float32List render(int frames, {bool end = false}) {
    if (!manual || _device == nullptr || frames <= 0) {
      throw StateError('No manual output');
    }
    if (end) _end(_device);
    final dst = calloc<Float>(frames * _channels);
    try {
      _render(_device, dst, frames);
      _update();
      return Float32List.fromList(dst.asTypedList(frames * _channels));
    } finally {
      calloc.free(dst);
    }
  }

  // A closure inside add() can share the timer's capture of this and
  // transitively capture UI objects through onPlayed.
  static Future<Pointer<Void>> _openDevice(
    int rate,
    int channels,
    bool manual,
  ) => Isolate.run(
    () => _open(rate, channels, rate * 8, rate * 3 ~/ 2, manual ? 1 : 0),
  );

  static Future<void> _release(Pointer<Void> ptr) =>
      Isolate.run(() => _close(ptr));
  Future<void> close() {
    _closed = true;
    _timer?.cancel();
    _history.clear();
    final ptr = _device;
    _device = nullptr;
    return _closing ??= ptr == nullptr ? Future.value() : _release(ptr);
  }
}
