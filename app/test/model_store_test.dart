import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_stems/engine/model_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final data = List<int>.generate(5000, (i) => i % 251);
  const spec = ModelSpec(
    file: 'm.ort',
    title: 'm',
    what: 'm',
    bytes: 5000,
    sha256: 'abc',
    url: 'https://example.invalid/m.ort',
  );

  late Directory dir;
  late HttpServer server;
  String? lastRange;
  String sum = 'abc';

  setUp(() async {
    HttpOverrides.global = null; // el binding de pruebas bloquea la red real
    dir = Directory.systemTemp.createTempSync('model_store_test');
    Directory('${dir.path}/models').createSync();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    lastRange = null;
    sum = 'abc';
    server.listen((req) async {
      lastRange = req.headers.value('range');
      var from = 0;
      if (lastRange != null) {
        from = int.parse(RegExp(r'bytes=(\d+)-').firstMatch(lastRange!)![1]!);
        req.response.statusCode = 206;
      }
      req.response.add(data.sublist(from));
      await req.response.close();
    });
    File('${dir.path}/models/base_url.txt')
        .writeAsStringSync('http://127.0.0.1:${server.port}');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('open_stems/platform'),
          (call) async => call.method == 'sha256' ? sum : null,
        );
  });

  tearDown(() async {
    await server.close(force: true);
    dir.deleteSync(recursive: true);
  });

  ModelStore store() =>
      ModelStore(dir.path, const MethodChannel('open_stems/platform'));

  test('descarga y deja el archivo con su nombre final', () async {
    final s = store();
    final ok = await s.download(spec, ModelDownload(), (_, _) {});
    expect(ok, isTrue);
    expect(s.installed(spec), isTrue);
    expect(s.file(spec).lengthSync(), 5000);
    expect(File('${s.file(spec).path}.part').existsSync(), isFalse);
  });

  test('reanuda una descarga a medias con Range', () async {
    final s = store();
    File('${s.file(spec).path}.part').writeAsBytesSync(data.sublist(0, 2000));
    final ok = await s.download(spec, ModelDownload(), (_, _) {});
    expect(ok, isTrue);
    expect(lastRange, 'bytes=2000-');
    expect(s.file(spec).readAsBytesSync(), data);
  });

  test('huella distinta: descarta el archivo y no lo instala', () async {
    final s = store();
    sum = 'otra';
    await expectLater(
      s.download(spec, ModelDownload(), (_, _) {}),
      throwsA(isA<ModelDownloadException>()),
    );
    expect(s.installed(spec), isFalse);
    expect(s.partial(spec), 0);
  });

  test('cancelar conserva lo bajado y no instala', () async {
    final s = store();
    final h = ModelDownload()..cancel();
    final ok = await s.download(spec, h, (_, _) {});
    expect(ok, isFalse);
    expect(s.installed(spec), isFalse);
  });
}
