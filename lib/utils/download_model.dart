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
  return '${directory.path}/$path';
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
