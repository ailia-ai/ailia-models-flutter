import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

class DownloadException implements Exception {
  DownloadException(this.filename, this.cause);

  final String filename;
  final Object cause;

  @override
  String toString() => 'Download failed: $filename\n${_details(cause)}';

  static String _details(Object error) {
    if (error is FileSystemException) {
      final os = error.osError;
      // ENOSPC, ERROR_HANDLE_DISK_FULL and ERROR_DISK_FULL.
      if (os?.errorCode == 28 ||
          (Platform.isWindows &&
              (os?.errorCode == 39 || os?.errorCode == 112))) {
        return 'Storage is full. Free up disk space and retry.\n$os';
      }
      return 'Cannot save the file. Check storage and write permissions.\n$error';
    }
    if (error is SocketException) {
      if (error.message.toLowerCase().contains('host lookup') ||
          const {11001, 11002, 11004}.contains(error.osError?.errorCode)) {
        return 'DNS lookup failed. Check your network, DNS and proxy settings.\n$error';
      }
      return 'Cannot connect to the network. Check your connection and proxy settings.\n$error';
    }
    if (error is TimeoutException) {
      return 'Download timed out. Check your network and proxy settings.';
    }
    if (error is TlsException) {
      return 'Secure connection failed. Check the server or proxy certificate.\n$error';
    }
    if (error is HttpException || error is http.ClientException) {
      final message = error is HttpException
          ? error.message
          : (error as http.ClientException).message;
      if (message.startsWith('Invalid proxy configuration')) {
        // dart:io includes the entire proxy URL (possibly credentials).
        return 'Invalid proxy configuration. Check the proxy address and port.';
      }
      if (RegExp(r'\b407\b').hasMatch(message)) {
        return 'HTTP 407: Proxy authentication required. Check your proxy settings.';
      }
      return message;
    }
    return error.toString();
  }
}
