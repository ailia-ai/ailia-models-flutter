import 'package:flutter/widgets.dart';
import '../utils/qnn_env.dart';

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
