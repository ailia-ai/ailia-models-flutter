import 'dart:async';
import 'dart:io';

import 'package:ailia/ailia_license.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'download_error.dart';
import 'model_downloader.dart';
import 'proxy_client.dart';

Future<Directory> getDocumentsDirectory(String subFolder) async {
  final doc = await getApplicationDocumentsDirectory();
  final dir = Directory(p.join(doc.path, 'ailia MODELS flutter', subFolder));
  if (!dir.existsSync()) dir.createSync(recursive: true);
  return dir;
}

Future<String> getModelPath(String path) async {
  final directory = await getDocumentsDirectory('models');
  return '${directory.path}/${modelCachePath(path)}';
}

String modelCachePath(String path) {
  // Gemma 1.6 uses the same filenames as incompatible 1.5.1 packages.
  if (path.startsWith('gemma4-') && path.endsWith('.qnn') &&
      (path.contains('-fp16-') || path.contains('-int16-'))) {
    path = 'gemma/qnn/v1.6.0/$path';
  }
  return path;
}

/// The SDK may need to fetch a license before the first model download.
Future<void> checkAndDownloadLicense() async {
  try {
    await http.runWithClient(
      AiliaLicense.checkAndDownloadLicense,
      ProxyClient.new,
    );
  } on IOException catch (error) {
    throw DownloadException('AILIA.lic', error);
  } on http.ClientException catch (error) {
    throw DownloadException('AILIA.lic', error);
  }
}

Future<File> downloadModel(
  String url,
  String filename, {
  DownloadProgress? onProgress,
  ModelDownloader? downloader,
}) async {
  try {
    final file = File(await getModelPath(filename));
    await (downloader ?? ModelDownloader()).download(
      Uri.parse(url),
      file,
      onProgress ?? (_, _) {},
    );
    return file;
  } on IOException catch (error) {
    throw DownloadException(filename, error);
  } on http.ClientException catch (error) {
    throw DownloadException(filename, error);
  } on TimeoutException catch (error) {
    throw DownloadException(filename, error);
  }
}
