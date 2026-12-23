import 'dart:io';

import 'package:detect_proxy_setting/detect_proxy_setting.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:proxy_setting_platform_interface/proxy_setting_platform_interface.dart';

/// Resolve the OS proxy for the actual HTTPS destination, including system
/// bypass rules. A retry can pick up a changed network without restarting.
class ProxyClient extends http.BaseClient {
  final _http = HttpClient()..connectionTimeout = const Duration(seconds: 30);
  late final _client = IOClient(_http);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    ProxySetting? setting;
    if (!Platform.isLinux) {
      try {
        setting = await proxySetting(url: request.url.toString());
      } on Exception {
        // An unavailable platform plugin should still allow environment proxies.
      }
    }
    _http.findProxy = (uri) => resolveProxy(uri, setting);
    return _client.send(request);
  }

  @override
  void close() => _client.close();
}

String resolveProxy(
  Uri uri,
  ProxySetting? setting, {
  Map<String, String>? environment,
}) {
  // Windows may report WinHTTP's direct mode while the user's proxy is on.
  if (setting != null &&
      (setting.mode == ProxySettingModeEnum.proxy || Platform.isWindows)) {
    var address = setting.proxy.trim();
    if (RegExp(r'^[a-zA-Z]+=').hasMatch(address)) {
      // Windows Internet Options may return a per-protocol list.
      final entries = <String, String>{};
      for (final entry in address.split(RegExp(r'[;\s]+'))) {
        final i = entry.indexOf('=');
        if (i > 0) {
          entries[entry.substring(0, i).toLowerCase()] = entry.substring(i + 1);
        }
      }
      address =
          entries[uri.scheme] ?? entries['http'] ?? entries['https'] ?? '';
    }
    if (address.isNotEmpty) {
      for (final rule in setting.proxyBypass.toLowerCase().split(
        RegExp(r'[;,\s]+'),
      )) {
        if (rule == '*' ||
            rule == uri.host ||
            (rule == '<local>' && !uri.host.contains('.')) ||
            (rule.startsWith('*.') && uri.host.endsWith(rule.substring(1))) ||
            (rule.startsWith('.') && uri.host.endsWith(rule))) {
          return 'DIRECT';
        }
      }
      return HttpClient.findProxyFromEnvironment(
        uri,
        environment: {'${uri.scheme}_proxy': address},
      );
    }
  }

  final env = environment ?? Platform.environment;
  // An HTTP forward proxy can also tunnel HTTPS with CONNECT.
  if (uri.isScheme('https') &&
      env['https_proxy'] == null &&
      env['HTTPS_PROXY'] == null) {
    return HttpClient.findProxyFromEnvironment(
      uri.replace(scheme: 'http'),
      environment: env,
    );
  }
  return HttpClient.findProxyFromEnvironment(uri, environment: env);
}
