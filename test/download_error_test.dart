import 'dart:async';
import 'dart:io';

import 'package:ailia_models_flutter/utils/download_error.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

void main() {
  String details(Object error) =>
      DownloadException('model.onnx', error).toString();

  test('network and DNS errors retain the filename and OS details', () {
    final offline = details(
      const SocketException(
        'Network is unreachable',
        osError: OSError('Network is unreachable', 101),
      ),
    );
    expect(offline, contains('model.onnx'));
    expect(offline, contains('Cannot connect to the network'));
    expect(offline, contains('101'));
    final dns = details(
      const SocketException("Failed host lookup: 'storage.googleapis.com'"),
    );
    expect(dns, contains('DNS lookup failed'));
    expect(dns, contains('storage.googleapis.com'));
    expect(details(TimeoutException('timeout')), contains('timed out'));
  });

  test('full storage is distinct from other file errors', () {
    expect(
      details(
        const FileSystemException('write', 'model.tmp', OSError('ENOSPC', 28)),
      ),
      contains('Storage is full'),
    );
    expect(
      details(
        const FileSystemException('write', 'model.tmp', OSError('denied', 13)),
      ),
      contains('permissions'),
    );
  });

  test(
    'HTTP errors retain status but invalid proxy settings hide credentials',
    () {
      expect(
        details(const HttpException('HTTP 403 from storage.googleapis.com')),
        contains('HTTP 403'),
      );
      expect(
        details(
          http.ClientException(
            'Invalid proxy configuration PROXY me:secret@proxy:abc',
          ),
        ),
        isNot(contains('secret')),
      );
    },
  );
}
