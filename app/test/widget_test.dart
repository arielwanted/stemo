import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:open_stems/main.dart';

void main() {
  testWidgets('sin modelo, ofrece descargarlo', (tester) async {
    final dir = Directory.systemTemp.createTempSync('open_stems_test');
    addTearDown(() => dir.deleteSync(recursive: true));
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('open_stems/platform'),
      (call) async => call.method == 'info'
          ? {
              'filesDir': dir.path,
              'cacheDir': dir.path,
              'totalRam': 8 << 30,
              'cores': 8,
            }
          : null,
    );

    await tester.pumpWidget(const OpenStemsApp());
    await tester.pumpAndSettle();

    expect(find.text('Falta descargar el modelo'), findsOneWidget);
    expect(find.text('Descargar modelos'), findsOneWidget);
    expect(find.text('Separar canción'), findsNothing);
  });
  testWidgets('con modelo y sin canciones, invita a separar', (tester) async {
    final dir = Directory.systemTemp.createTempSync('open_stems_test');
    addTearDown(() => dir.deleteSync(recursive: true));
    Directory('${dir.path}/models').createSync();
    File('${dir.path}/models/htdemucs_fp16w.ort').writeAsBytesSync([0]);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('open_stems/platform'),
      (call) async => call.method == 'info'
          ? {
              'filesDir': dir.path,
              'cacheDir': dir.path,
              'totalRam': 8 << 30,
              'cores': 8,
            }
          : null,
    );

    await tester.pumpWidget(const OpenStemsApp());
    await tester.pumpAndSettle();

    expect(find.text('Aún no hay canciones'), findsOneWidget);
    expect(find.text('Separar canción'), findsOneWidget);

    expect(find.text('Listas'), findsNothing);

    await tester.tap(find.text('Separar canción'));
    await tester.pumpAndSettle();
    expect(find.text('Elegir archivo'), findsOneWidget);
    expect(
      find.text('Falta el modelo htdemucs_int8_matmul.ort'),
      findsOneWidget,
    );
  });
}
