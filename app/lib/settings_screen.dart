import 'i18n.dart';

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import 'engine/model_store.dart';
import 'main.dart';

import 'package:flutter/services.dart';

import 'models_screen.dart';
import 'ui/palette.dart';

/// Ajustes guardados en `filesDir/ajustes.json` (sin dependencias extra).
/// Solo el build de GitHub lleva el aviso de donación (`--dart-define=DONACIONES=true`);
/// el de Google Play nunca (política de pagos).
const kDonations = bool.fromEnvironment('DONACIONES');
const kDonateUrl = String.fromEnvironment('DONACION_URL');

class Settings {
  Settings({
    this.quality = Quality.normal,
    this.theme = AppThemeMode.dark,
    this.language = AppLanguage.auto,
  });
  Quality quality;
  AppThemeMode theme;
  AppLanguage language;

  static File _file(String filesDir) => File('$filesDir/ajustes.json');

  static Settings load(String filesDir) {
    try {
      final j = jsonDecode(_file(filesDir).readAsStringSync());
      final m = j as Map<String, Object?>;
      return Settings(
        quality: Quality.values.firstWhere(
          (q) => q.name == m['quality'],
          orElse: () => Quality.normal,
        ),
        theme: AppThemeMode.values.firstWhere(
          (t) => t.name == m['theme'],
          orElse: () => AppThemeMode.dark,
        ),
        language: AppLanguage.values.firstWhere(
          (l) => l.name == m['language'],
          orElse: () => AppLanguage.auto,
        ),
      );
    } on Object {
      return Settings(); // sin archivo o dañado: valores por defecto
    }
  }

  void save(String filesDir) => _file(filesDir).writeAsStringSync(
    jsonEncode({
      'quality': quality.name,
      'theme': theme.name,
      'language': language.name,
    }),
    flush: true,
  );
}

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.info});
  final DeviceInfo info;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  String _gb(num mb) =>
      '${(mb / 1024).toStringAsFixed(1).replaceAll('.', tr(',', '.'))} GB';

  Future<void> _openModels() async {
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => ModelsScreen(info: widget.info)),
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final info = widget.info;
    Widget heading(String s) => Padding(
      padding: const EdgeInsets.fromLTRB(20, 28, 20, 4),
      child: Semantics(
        header: true,
        child: Text(
          s,
          style: t.titleSmall?.copyWith(
            color: Palette.muted,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
    return Scaffold(
      appBar: AppBar(title: Text(tr('Ajustes', 'Settings'))),
      body: ListView(
        children: [
          heading(tr('Apariencia', 'Appearance')),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
            child: ValueListenableBuilder<AppThemeMode>(
              valueListenable: appThemeMode,
              builder: (context, mode, _) => SegmentedButton<AppThemeMode>(
                showSelectedIcon: false,
                segments: [
                  for (final m in AppThemeMode.values)
                    ButtonSegment(value: m, label: Text(m.label)),
                ],
                selected: {mode},
                onSelectionChanged: (v) {
                  appThemeMode.value = v.first;
                  (Settings.load(
                    widget.info.filesDir,
                  )..theme = v.first).save(widget.info.filesDir);
                },
              ),
            ),
          ),
          heading(tr('Idioma', 'Language')),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
            child: ValueListenableBuilder<AppLanguage>(
              valueListenable: appLanguage,
              builder: (context, language, _) => SegmentedButton<AppLanguage>(
                showSelectedIcon: false,
                segments: [
                  for (final l in AppLanguage.values)
                    ButtonSegment(
                      value: l,
                      label: Text(switch (l) {
                        AppLanguage.auto => tr('Automático', 'Automatic'),
                        AppLanguage.es => 'Español',
                        AppLanguage.en => 'English',
                      }),
                    ),
                ],
                selected: {language},
                onSelectionChanged: (v) {
                  (Settings.load(
                    widget.info.filesDir,
                  )..language = v.first).save(widget.info.filesDir);
                  appLanguage.value = v.first;
                },
              ),
            ),
          ),
          heading(tr('Modelos', 'Models')),
          ListTile(
            title: Text(tr('Modelos de la app', 'App models')),
            subtitle: Text(
              tr(
                '${kModels.where((m) => File('${widget.info.filesDir}/models/${m.file}').existsSync()).length}'
                    ' de ${kModels.length} instalados · descargar o quitar',
                '${kModels.where((m) => File('${widget.info.filesDir}/models/${m.file}').existsSync()).length} of ${kModels.length} installed · download or remove',
              ),
              style: TextStyle(color: Palette.muted),
            ),
            trailing: Icon(Icons.chevron_right, color: Palette.muted),
            onTap: _openModels,
          ),
          heading(tr('Acerca de', 'About')),
          ListTile(
            title: Text(
              tr(
                'Todo se procesa en el teléfono',
                'Everything runs on your phone',
              ),
            ),
            subtitle: Text(
              tr(
                'Ninguna canción sale del dispositivo. Internet solo sirve para descargar los modelos. Sin cuentas ni pagos.',
                'No song ever leaves the device. Internet is only used to download the models. No accounts, no payments.',
              ),
              style: TextStyle(color: Palette.muted),
            ),
          ),
          ListTile(
            title: Text(tr('Este teléfono', 'This phone')),
            subtitle: Text(
              tr(
                '${info.cores} núcleos · ${_gb(info.totalRamMb)} de RAM',
                '${info.cores} cores · ${_gb(info.totalRamMb)} of RAM',
              ),
              style: TextStyle(
                color: Palette.muted,
                fontFeatures: Palette.tabular,
              ),
            ),
          ),
          ListTile(
            title: Text(tr('Licencias', 'Licenses')),
            subtitle: Text(
              tr(
                'App libre GPL-3.0 · HTDemucs, ONNX Runtime, Beat This!, '
                    'whisper.cpp y Whisper (MIT) · SoundTouch (LGPL-2.1) · '
                    'Chordino (GPL-2.0+)',
                'Free software, GPL-3.0 · HTDemucs, ONNX Runtime, Beat This!, whisper.cpp and Whisper (MIT) · SoundTouch (LGPL-2.1) · Chordino (GPL-2.0+)',
              ),
              style: TextStyle(color: Palette.muted),
            ),
            trailing: Icon(Icons.chevron_right, color: Palette.muted),
            onTap: () => showLicensePage(
              context: context,
              applicationName: 'Stemo',
              applicationLegalese: 'GPL-3.0',
            ),
          ),
          if (kDonations && kDonateUrl.isNotEmpty)
            ListTile(
              title: Text(tr('Apoyar el proyecto', 'Support the project')),
              subtitle: Text(
                tr(
                  'Stemo es gratis y libre. Si te sirve, puedes ayudar a mantenerla.',
                  'Stemo is free and open source. If it\'s useful to you, you can help keep it going.',
                ),
                style: TextStyle(color: Palette.muted),
              ),
              trailing: Icon(Icons.open_in_new, color: Palette.muted),
              onTap: () =>
                  const MethodChannel('open_stems/platform')
                      .invokeMethod<void>('openUrl', {'url': kDonateUrl}),
            ),
          const SizedBox(height: 32),
        ],
      ),
    );
  }
}
