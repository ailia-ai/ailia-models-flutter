import 'dart:async';
import 'dart:typed_data';
import 'package:ailia_models_flutter/utils/pcm_output.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'device setup keeps unsendable playback callbacks on the UI isolate',
    () async {
      final played = Completer<int>();
      final output = PcmOutput(
        manual: true,
        onPlayed: (pcm, _, _) => played.complete(pcm.length),
      );
      addTearDown(output.close);
      await output.add(Float64List(100), 1000, 1);
      output.render(100, end: true);
      expect(await played.future, 100);
    },
  );

  test('stereo wrap, backpressure, buffering and short tail', () async {
    final played = <double>[];
    final p = PcmOutput(
      manual: true,
      onPlayed: (pcm, _, _) => played.addAll(pcm),
    );
    addTearDown(p.close);
    final data = Float64List.fromList(List.generate(20000, (i) => i / 32768));
    await p.add(data.sublist(0, 2000), 1000, 2);
    expect(p.render(50), everyElement(0));
    expect(p.pending, 1000);
    await p.add(data.sublist(2000, 16000), 1000, 2);
    final pending = p.add(data.sublist(16000), 1000, 2);
    expect(p.pending, 8000);
    expect(p.render(7000), data.sublist(0, 14000));
    await pending;
    expect(p.render(3000), data.sublist(14000));
    expect(played, data);
    expect(p.underruns, 0);
    expect(p.render(100), everyElement(0));
    expect(p.underruns, 1);
    await p.add(data.sublist(0, 400), 1000, 2);
    expect(p.render(10), everyElement(0));
    expect(p.render(200, end: true), data.sublist(0, 400));
    await p.finish();
    expect(p.pending, 0);
  });
  test('stop unblocks a writer waiting for ring space', () async {
    final p = PcmOutput(manual: true);
    await p.add(Float64List(8000), 1000, 1);
    final waiting = p.add(Float64List(100), 1000, 1);
    await p.close();
    await waiting;
    await p.close();
  });
}
