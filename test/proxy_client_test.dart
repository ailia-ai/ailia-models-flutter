import 'dart:io';

import 'package:ailia_models_flutter/screens/demo/demo_session.dart';
import 'package:ailia_models_flutter/utils/proxy_client.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proxy_setting_platform_interface/proxy_setting_platform_interface.dart';

class _SystemProxy extends ProxySettingPlatform {
  _SystemProxy(this.port);
  final int port;
  String? target;

  @override
  Future<ProxySetting?> proxySetting({String? url}) async {
    target = url;
    return ProxySetting(
      mode: ProxySettingModeEnum.proxy,
      proxy: '127.0.0.1:$port',
    );
  }
}

// Use a real loopback socket instead of the widget test HTTP stub.
class _LoopbackOverrides extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final gcs = Uri.https('storage.googleapis.com', '/ailia-models/test');
  test('GCS uses the system HTTPS proxy and honors bypass rules', () {
    final setting = ProxySetting(
      mode: ProxySettingModeEnum.proxy,
      proxy: 'http=proxy:3128;https=http://secure:8080',
      proxyBypass: '<local>;localhost;*.example.com',
    );
    expect(resolveProxy(gcs, setting), 'PROXY secure:8080');
    expect(
      resolveProxy(Uri.parse('http://other.org'), setting),
      'PROXY proxy:3128',
    );
    for (final host in ['intranet', 'localhost', 'a.example.com']) {
      expect(resolveProxy(Uri.https(host), setting), 'DIRECT');
    }
    setting.proxyBypass = '.googleapis.com';
    expect(resolveProxy(gcs, setting), 'DIRECT');
  });

  test(
    'HTTPS_PROXY takes precedence over HTTP_PROXY and respects NO_PROXY',
    () {
      final env = {'HTTP_PROXY': 'http://proxy:8080'};
      expect(resolveProxy(gcs, null, environment: env), 'PROXY proxy:8080');
      env['https_proxy'] = 'http://other:8888/';
      expect(
        resolveProxy(gcs, ProxySetting(), environment: env),
        'PROXY other:8888',
      );
      env['NO_PROXY'] = 'localhost,storage.googleapis.com';
      expect(resolveProxy(gcs, null, environment: env), 'DIRECT');
      expect(resolveProxy(gcs, null, environment: {}), 'DIRECT');
    },
  );

  test(
    'GCS HTTPS requests use CONNECT and surface proxy authentication failures',
    () async {
      final proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final previous = ProxySettingPlatform.instance;
      final setting = _SystemProxy(proxy.port);
      ProxySettingPlatform.instance = setting;
      final session = DemoSession();
      final directory = Directory.systemTemp.createTempSync('model-proxy-');
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async => directory.path);
      addTearDown(() async {
        session.dispose();
        messenger.setMockMethodCallHandler(channel, null);
        directory.deleteSync(recursive: true);
        ProxySettingPlatform.instance = previous;
        await proxy.close(force: true);
      });
      final request = proxy.first;
      final download = HttpOverrides.runWithHttpOverrides(
        () => session.downloadModelList(['test', 'nested/model.onnx']),
        _LoopbackOverrides(),
      );
      final connect = await request;
      expect(setting.target, '$gcs/model.onnx');
      expect(connect.method, 'CONNECT');
      expect(connect.headers.host, 'storage.googleapis.com');
      connect.response.statusCode = HttpStatus.proxyAuthenticationRequired;
      await connect.response.close();
      expect(await download, isFalse);
      expect(session.errorText, contains('nested/model.onnx'));
      expect(session.errorText, contains('Proxy authentication required'));
      expect(session.status, isEmpty);
      expect(session.downloadProgress, isNull);
      expect(directory.listSync(recursive: true).whereType<File>(), isEmpty);
    },
    skip: Platform.isLinux,
  );
}
