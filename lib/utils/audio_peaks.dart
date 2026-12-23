import 'dart:math' as math;

List<double> audioPeaks(List<double> samples, int sampleRate) {
  final blockSize = math.max(1, sampleRate ~/ 100);
  final blocks = <double>[];
  for (int i = 0; i + blockSize <= samples.length; i += blockSize) {
    double peak = 0;
    for (int j = i; j < i + blockSize; j++) {
      peak = math.max(peak, samples[j].abs());
    }
    blocks.add(peak);
  }
  return blocks;
}
