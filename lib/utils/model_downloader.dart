import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'proxy_client.dart';

typedef DownloadProgress = void Function(int downloaded, int total);

class DownloadCancelled implements Exception {
  const DownloadCancelled();
}

/// Only one writer may own a model's .tmp file, including when a demo and
/// Voice Agent request the same model. Cancellation belongs to the caller.
final _inflight = <String, Future<void>>{};

class ModelDownloader {
  ModelDownloader({http.Client Function()? client})
    : _clientFactory = client ?? ProxyClient.new;

  final http.Client Function() _clientFactory;
  final _cancelled = Completer<void>();
  final _clients = <http.Client>{};

  void cancel() {
    if (_cancelled.isCompleted) return;
    _cancelled.complete();
    for (final client in _clients) {
      client.close();
    }
    _clients.clear();
  }

  void _check() {
    if (_cancelled.isCompleted) throw const DownloadCancelled();
  }

  Future<void> download(Uri url, File file, DownloadProgress progress) async {
    final key = p.normalize(file.absolute.path);
    while (true) {
      _check();
      final active = _inflight[key];
      if (active == null) break;
      try {
        await Future.any([active, _cancelled.future]);
        _check();
        return;
      } on DownloadCancelled {
        // The writer was stopped. A live waiter can take over after cleanup.
        _check();
      }
    }

    final transfer = _transfer(url, file, progress);
    _inflight[key] = transfer;
    try {
      await transfer;
    } finally {
      _inflight.remove(key);
    }
  }

  Future<void> _transfer(Uri url, File file, DownloadProgress progress) async {
    final partial = File('${file.path}.tmp');
    const timeout = Duration(seconds: 60);
    http.Client? client;
    try {
      if (await file.exists()) return;
      await file.parent.create(recursive: true);
      _check();
      client = _clientFactory();
      _clients.add(client);
      final request = http.Request('GET', url)
        ..headers['Accept-Encoding'] = 'identity';
      final response = await Future.any([
        client.send(request).timeout(timeout),
        _cancelled.future.then<http.StreamedResponse>(
          (_) => throw const DownloadCancelled(),
        ),
      ]);
      _check();
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException(
          'HTTP ${response.statusCode} from ${url.host}',
          uri: url,
        );
      }

      var bytes = 0;
      final expected = response.contentLength;
      // Await each write for backpressure and immediate filesystem errors.
      final output = await partial.open(mode: FileMode.write);
      try {
        await for (final chunk in response.stream.timeout(timeout)) {
          _check();
          await output.writeFrom(chunk);
          bytes += chunk.length;
          progress(bytes, expected ?? 0);
        }
        await output.flush();
      } finally {
        await output.close();
      }
      _check();
      if (bytes == 0 || (expected != null && expected != bytes)) {
        throw HttpException(
          'Incomplete download: received $bytes of ${expected ?? "unknown"} bytes',
        );
      }
      await partial.rename(file.path);
    } catch (_) {
      _check();
      rethrow;
    } finally {
      if (client != null && _clients.remove(client)) client.close();
      try {
        if (await partial.exists()) await partial.delete();
      } on FileSystemException {
        // Preserve the original error. The next attempt truncates this file.
      }
    }
  }
}
