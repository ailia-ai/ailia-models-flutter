import 'dart:io';
import 'package:code_assets/code_assets.dart';
import 'package:crypto/crypto.dart';
import 'package:hooks/hooks.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';

Future<void> main(List<String> args) => build(args, (input, output) async {
  if (!input.config.buildCodeAssets) return;
  const version = '0.11.23';
  const digest =
      '7e4f3f13c8fe66df2080ac3dd12a89193e3c2463cb7f067c798abd7331cd8ee6';
  final dir = Directory.fromUri(
    input.outputDirectoryShared.resolve('miniaudio-$version/'),
  );
  await dir.create(recursive: true);
  final header = File.fromUri(dir.uri.resolve('miniaudio.h'));
  if (!await header.exists() ||
      (await sha256.bind(header.openRead()).first).toString() != digest) {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 30);
    final temp = File('${header.path}.$pid');
    try {
      final request = await client.getUrl(
        Uri.parse(
          'https://raw.githubusercontent.com/mackron/miniaudio/$version/miniaudio.h',
        ),
      );
      final response = await request.close();
      if (response.statusCode != 200) {
        throw HttpException('miniaudio: HTTP ${response.statusCode}');
      }
      await response.pipe(temp.openWrite());
      if ((await sha256.bind(temp.openRead()).first).toString() != digest) {
        throw StateError('miniaudio checksum mismatch');
      }
      await temp.rename(header.path);
    } finally {
      client.close(force: true);
      if (await temp.exists()) await temp.delete();
    }
  }
  final os = input.config.code.targetOS;
  await CBuilder.library(
    name: 'ailia_pcm',
    assetName: 'utils/pcm_output.dart',
    sources: ['native/pcm.c'],
    // miniaudio uses AVAudioSession on iOS. CBuilder's language selects
    // framework linking, but Clang still infers C from the .c extension.
    language: os == OS.iOS ? Language.objectiveC : Language.c,
    flags: [
      if (os == OS.iOS) ...['-x', 'objective-c'],
    ],
    includes: [dir.path],
    libraries: [
      if (os == OS.linux || os == OS.android) ...['m', 'dl'],
      if (os == OS.linux) 'pthread',
      if (os == OS.android) 'log',
    ],
    frameworks: [
      if (os == OS.iOS) ...['Foundation', 'AVFoundation'],
      if (os == OS.iOS || os == OS.macOS) ...[
        'CoreFoundation',
        'CoreAudio',
        'AudioToolbox',
      ],
    ],
  ).run(input: input, output: output);
});
